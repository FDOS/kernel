/* MDVMM core - the VGA graphics modes on the UEFI framebuffer
 *
 * A UEFI machine has no video BIOS to set VGA modes, and often no VGA
 * hardware behind the legacy ports and A0000h either. For the mode DOS
 * games use - 13h, 320x200 in 256 colours, one byte per pixel at A000:0 -
 * the monitor is the display card:
 *  - INT 10h AH=00h AL=13h puts 64 KB of memory at A0000h
 *  - the palette (DAC, ports 3C6h-3C9h) and the status port 3DAh are the
 *    monitor's: V86 programs through the I/O bitmap; DPMI clients, which
 *    run with I/O privilege, through I/O breakpoints in the debug
 *    registers (the access is seen after it happened: a write is noted, a
 *    read gets its value put into AL afterwards)
 *  - INT 10h palette and pixel functions
 *  - about 30 times a second the picture is drawn on the framebuffer,
 *    enlarged by a whole factor and centred
 *  - "unchained" 256 colours (mode X and its relatives: mode 13h with the
 *    sequencer's chain-4 bit off, which games set for page flipping and
 *    320x240): four memory planes, the card's write modes and latches.
 *    A0000h is unmapped then; every access faults and the instruction is
 *    run by the monitor (vgaemu.c). The picture's height and start come
 *    from the CRT controller's registers.
 *  - the 16 colour modes 0Dh (320x200), 0Eh (640x200), 10h (640x350) and
 *    12h (640x480): the same four planes, a bit of each per pixel, and the
 *    attribute controller's 16 palette registers in front of the DAC.
 *    Drawn only when video memory, a register or the palette changed.
 *  - text through INT 10h in the graphics modes (the 8x16 font; 14 and 8
 *    lines of it in the 350 and 200 line modes)
 * Not here: split screen, pixel panning, blinking, the CGA modes 04h-06h
 * and the monochrome ones 0Fh, 11h. One program at a time has the mode:
 * the one on the display.
 */
#include "core.h"

#define VGA_LIN   0xA0000u
#define VGA_PAGES 16

static uint32_t W = 320, H = 200;       /* the mode's size */
static uint8_t vmode = 0x13;
static int ega;                         /* a 16 colour mode: planar, and through attr[] */
static uint8_t attr[32], attr_idx;      /* attribute controller (3C0h) */
static int attr_flip;                   /* its next write is data */
static int dirty;                       /* planes or registers changed since the last picture */

static int active, owner;
static uint32_t pages[VGA_PAGES];
static uint8_t dac[256][3];             /* 6 bit components */
static uint32_t pal[256];               /* as framebuffer pixels */
static int widx, wsub, ridx, rsub;
static uint8_t wcomp[3];
static uint32_t status_reads, last_ms;
static int pal_dirty;
static int dac_reading;                 /* 3C7h was written last, not 3C8h */

/* the registers programs set, and the four planes of the unchained mode */
#define PLANES_VIRT 0xEF000000u         /* 4 x 64 KB (core.h) */
static uint8_t *const plane_mem = (uint8_t *)PLANES_VIRT;
static int planes_mapped;
static int planar;                      /* chain-4 off: A0000h goes through vga_mem_* */
static uint8_t seq[8], gc[16], crtc[32], latch[4];
static uint8_t seq_idx, gc_idx, crtc_idx;
static uint32_t shown_h, shown_s;       /* the picture's geometry on the framebuffer */

#define PLANE(p, a) plane_mem[((uint32_t)(p) << 16) | ((a) & 0xffff)]

unsigned long mdvmm_ms(void);

static void set_dac(int i, uint8_t r, uint8_t g, uint8_t b)
{
  uint32_t r8, g8, b8;

  i &= 255;
  dac[i][0] = r & 63;
  dac[i][1] = g & 63;
  dac[i][2] = b & 63;
  r8 = (uint32_t)(dac[i][0] << 2 | dac[i][0] >> 4);
  g8 = (uint32_t)(dac[i][1] << 2 | dac[i][1] >> 4);
  b8 = (uint32_t)(dac[i][2] << 2 | dac[i][2] >> 4);
  pal[i] = boot.fb_format == FB_RGBX ? r8 | g8 << 8 | b8 << 16 : b8 | g8 << 8 | r8 << 16;
  pal_dirty = 1;
}

/* the palette a VGA BIOS sets for mode 13h: 16 EGA colours, 16 greys,
   then a colour circle in three brightnesses (close to the original) */
static void default_palette(void)
{
  static const uint8_t ega[16][3] = {
    { 0, 0, 0 }, { 0, 0, 42 }, { 0, 42, 0 }, { 0, 42, 42 }, { 42, 0, 0 }, { 42, 0, 42 }, { 42, 21, 0 },
    { 42, 42, 42 }, { 21, 21, 21 }, { 21, 21, 63 }, { 21, 63, 21 }, { 21, 63, 63 }, { 63, 21, 21 },
    { 63, 21, 63 }, { 63, 63, 21 }, { 63, 63, 63 } };
  static const uint8_t grey[16] = { 0, 5, 8, 11, 14, 17, 20, 24, 28, 32, 36, 40, 45, 50, 56, 63 };
  static const uint8_t top[3] = { 63, 28, 16 }, low[3][3] = { { 0, 31, 45 }, { 0, 14, 20 }, { 0, 8, 11 } };
  int i, level, sat, hue;

  for (i = 0; i < 16; i++)
    set_dac(i, ega[i][0], ega[i][1], ega[i][2]);
  for (i = 0; i < 16; i++)
    set_dac(16 + i, grey[i], grey[i], grey[i]);
  i = 32;
  for (level = 0; level < 3; level++)
    for (sat = 0; sat < 3; sat++)
      for (hue = 0; hue < 24; hue++)
      {
        /* around the circle: blue, magenta, red, yellow, green, cyan */
        uint32_t hi = top[level], lo = low[sat][level], seg = (uint32_t)hue / 4, step = (uint32_t)hue % 4;
        uint32_t up = lo + (hi - lo) * step / 4, down = hi - (hi - lo) * step / 4, r, g, b;
        switch (seg)
        {
          case 0: r = up; g = lo; b = hi; break;
          case 1: r = hi; g = lo; b = down; break;
          case 2: r = hi; g = up; b = lo; break;
          case 3: r = down; g = hi; b = lo; break;
          case 4: r = lo; g = hi; b = up; break;
          default: r = lo; g = down; b = hi; break;
        }
        set_dac(i++, (uint8_t)r, (uint8_t)g, (uint8_t)b);
      }
  while (i < 256)
    set_dac(i++, 0, 0, 0);
}

/* the 16 colour modes: the palette registers and the DAC as a VGA BIOS
   sets them. 200 line modes: registers 8-15 point at 10h-17h (the CGA
   colours with intensity); the others at the EGA's 64 colours. */
static void ega_palette(int lines200)
{
  static const uint8_t reg64[16] = { 0, 1, 2, 3, 4, 5, 0x14, 7, 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f };
  static const uint8_t cga[16][3] = {
    { 0, 0, 0 }, { 0, 0, 42 }, { 0, 42, 0 }, { 0, 42, 42 }, { 42, 0, 0 }, { 42, 0, 42 }, { 42, 21, 0 },
    { 42, 42, 42 }, { 21, 21, 21 }, { 21, 21, 63 }, { 21, 63, 21 }, { 21, 63, 63 }, { 63, 21, 21 },
    { 63, 21, 63 }, { 63, 63, 21 }, { 63, 63, 63 } };
  int i;

  memset(attr, 0, sizeof(attr));
  for (i = 0; i < 16; i++)
    attr[i] = lines200 ? (uint8_t)(i < 8 ? i : 0x10 + (i - 8)) : reg64[i];
  attr[0x10] = 0x01;
  attr[0x12] = 0x0f;
  for (i = 0; i < 64; i++)
    if (lines200)
    {
      const uint8_t *c = cga[((i >> 4) & 1) << 3 | (i & 7)];
      set_dac(i, c[0], c[1], c[2]);
    }
    else                                /* bits 0-2 blue green red: 2/3; bits 3-5: 1/3 */
      set_dac(i, (uint8_t)(((i >> 2) & 1) * 42 + ((i >> 5) & 1) * 21),
              (uint8_t)(((i >> 1) & 1) * 42 + ((i >> 4) & 1) * 21),
              (uint8_t)((i & 1) * 42 + ((i >> 3) & 1) * 21));
  for (i = 64; i < 256; i++)
    set_dac(i, 0, 0, 0);
}

/* the DAC entry a 16 colour pixel value is shown with */
static uint8_t attr_colour(int v)
{
  uint8_t c = attr[v & 15] & 0x3f;

  if (attr[0x10] & 0x80)                /* bits 4, 5 from the colour select register */
    c = (uint8_t)((c & 0x0f) | (attr[0x14] & 3) << 4);
  return (uint8_t)(c | (attr[0x14] & 0x0c) << 4);
}

static void debug_ports(int on)
{
  uint32_t cr4;

  __asm__("mov %%cr4, %0" : "=r"(cr4));
  if (on)
  {
    /* I/O breakpoints (CR4.DE) over the card's registers, 3C0h-3DFh: four
       of eight ports each, read or written, in every task */
    __asm__ volatile("mov %0, %%cr4" :: "r"(cr4 | 0x08));
    __asm__ volatile("mov %0, %%dr0" :: "r"(0x3c0u));
    __asm__ volatile("mov %0, %%dr1" :: "r"(0x3c8u));
    __asm__ volatile("mov %0, %%dr2" :: "r"(0x3d0u));
    __asm__ volatile("mov %0, %%dr3" :: "r"(0x3d8u));
    __asm__ volatile("mov %0, %%dr7" :: "r"(0xaaaa00aau | 0x400));
  }
  else
  {
    __asm__ volatile("mov %0, %%dr7" :: "r"(0x400u));
    __asm__ volatile("mov %0, %%cr4" :: "r"(cr4 & ~0x08u));
  }
}

static void ports(int on)
{
  uint16_t p;

  for (p = 0x3c0; p <= 0x3cf; p++)
    io_trap(p, on);
  io_trap(0x3d4, on);
  io_trap(0x3d5, on);
  io_trap(0x3da, on);
  debug_ports(on);
}

static void map_linear(int on)
{
  int i;

  for (i = 0; i < VGA_PAGES; i++)
    if (on)
      map_page(VGA_LIN + (uint32_t)i * 4096, pages[i], 7);
    else
      unmap_page(VGA_LIN + (uint32_t)i * 4096);
}

/* the sequencer's chain-4 bit changed: one byte per pixel at A0000h (on),
   or four planes behind it (off) */
static void set_planar(int on)
{
  uint8_t *lin = (uint8_t *)VGA_LIN;
  uint32_t o;

  if (on == planar)
    return;
  if (on)
  {
    /* as on the card: byte o of the chained memory is plane o & 3 */
    for (o = 0; o < 0x10000; o++)
      PLANE(o & 3, o & ~3u) = lin[o];
    map_linear(0);
  }
  else
  {
    map_linear(1);
    for (o = 0; o < 0x10000; o++)
      lin[o] = PLANE(o & 3, o & ~3u);
  }
  planar = on;
  shown_h = 0;
  kprintf("vga: %s\n", on ? "256 colours unchained (four planes)" : "256 colours chained");
}

/* a byte of video memory read in the planar mode: the latches are loaded */
uint8_t vga_mem_read(uint32_t off)
{
  int p;

  for (p = 0; p < 4; p++)
    latch[p] = PLANE(p, off);
  if (gc[5] & 8)                        /* read mode 1: colour compare */
  {
    uint8_t r = 0xff;
    for (p = 0; p < 4; p++)
      if (gc[7] & (1 << p))
        r &= (uint8_t)~(latch[p] ^ ((gc[2] >> p) & 1 ? 0xff : 0));
    return r;
  }
  return latch[gc[4] & 3];
}

/* ... and written: through the write mode, to the planes of the map mask */
void vga_mem_write(uint32_t off, uint8_t v)
{
  uint8_t mask = seq[2] & 15, bitmask = gc[8], func = (gc[3] >> 3) & 3, rot = gc[3] & 7;
  int mode = gc[5] & 3, p;

  dirty = 1;
  if (mode == 1)
  {
    for (p = 0; p < 4; p++)
      if (mask & (1 << p))
        PLANE(p, off) = latch[p];
    return;
  }
  if (mode == 0 || mode == 3)
    v = (uint8_t)(v >> rot | v << (8 - rot));
  if (mode == 3)
    bitmask &= v;
  for (p = 0; p < 4; p++)
  {
    uint8_t src;
    if (!(mask & (1 << p)))
      continue;
    if (mode == 2)
      src = (v >> p) & 1 ? 0xff : 0;
    else if (mode == 3 || (gc[1] & (1 << p)))
      src = (gc[0] >> p) & 1 ? 0xff : 0;  /* set/reset */
    else
      src = v;
    switch (func)
    {
      case 1: src &= latch[p]; break;
      case 2: src |= latch[p]; break;
      case 3: src ^= latch[p]; break;
    }
    PLANE(p, off) = (uint8_t)((src & bitmask) | (latch[p] & ~bitmask));
  }
}

/* A page fault at A0000h in the planar mode: the instruction is run by
   the monitor. v86: a V86 frame; code32: a 32 bit code segment. 1 if it
   was done. */
int vga_fault(struct frame *f, uint32_t addr, int v86, int code32)
{
  if (!active || !planar || addr < VGA_LIN || addr >= VGA_LIN + 0x10000)
    return 0;
  if (vgaemu(f, v86, code32))
    return 1;
  kprintf("vga: an instruction on video memory the monitor does not know, at %04x:%08x\n", f->cs, f->eip);
  return 0;
}

int vga_active(void)
{
  return active;
}

/* INT 10h AH=00h with a graphics mode (0Dh, 0Eh, 10h, 12h, 13h; keep: bit
   7 of the mode number, video memory is not cleared): 1 if the mode is set */
int vga_enter(int mode, int keep)
{
  uint32_t w, h, lines, ya, xs;
  int i;

  switch (mode)
  {
    case 0x0d: w = 320; h = 200; break;
    case 0x0e: w = 640; h = 200; break;
    case 0x10: w = 640; h = 350; break;
    case 0x12: w = 640; h = 480; break;
    case 0x13: w = 320; h = 200; break;
    default: return 0;
  }
  ya = mode == 0x0e ? 2 : 1;
  if (!boot.fb_phys || boot.fb_width < w || boot.fb_height < h * ya)
    return 0;
  for (i = 0; i < VGA_PAGES; i++)
    if (!pages[i] && !(pages[i] = page_alloc()))
      return 0;
  if (!planes_mapped)
  {
    for (i = 0; i < 64; i++)
    {
      uint32_t ph = page_alloc();
      if (!ph || !map_page(PLANES_VIRT + (uint32_t)i * 4096, ph, 3))
        return 0;
    }
    planes_mapped = 1;
  }
  W = w;
  H = h;
  vmode = (uint8_t)mode;
  ega = mode != 0x13;
  planar = ega;
  map_linear(1);
  if (!keep)
  {
    memset((void *)VGA_LIN, 0, VGA_PAGES * 4096);
    memset(plane_mem, 0, 0x40000);
  }
  if (ega)
    map_linear(0);                      /* every access through the planes */
  /* the registers as a VGA BIOS leaves them */
  memset(seq, 0, sizeof(seq));
  memset(gc, 0, sizeof(gc));
  memset(crtc, 0, sizeof(crtc));
  memset(latch, 0, sizeof(latch));
  lines = h == 200 ? 400 : h;
  seq[2] = 0x0f;
  seq[4] = ega ? 0x06 : 0x0e;           /* chain-4 in mode 13h */
  gc[5] = ega ? 0x00 : 0x40;
  gc[6] = 0x05;
  gc[7] = 0x0f;
  gc[8] = 0xff;
  crtc[0x07] = (uint8_t)(0x10 | ((lines - 1) & 0x100) >> 7 | ((lines - 1) & 0x200) >> 3);
  crtc[0x09] = mode == 0x13 ? 0x41 : h == 200 ? 0xc0 : 0x40;   /* 200 lines: every line twice */
  crtc[0x12] = (uint8_t)(lines - 1);
  crtc[0x13] = (uint8_t)(mode == 0x13 ? 40 : w / 16);
  crtc[0x14] = mode == 0x13 ? 0x40 : 0x00;
  crtc[0x17] = 0xa3;
  shown_h = 0;
  if (ega)
    ega_palette(h == 200);
  else
  {
    default_palette();
    memset(attr, 0, sizeof(attr));
    for (i = 0; i < 16; i++)
      attr[i] = (uint8_t)i;
    attr[0x10] = 0x41;
  }
  attr_idx = 0x20;
  attr_flip = 0;
  dirty = 1;
  widx = wsub = ridx = rsub = 0;
  owner = vm_current();
  if (!active)
    ports(1);
  active = 1;
  last_ms = 0;
  xs = boot.fb_width / w < boot.fb_height / (h * ya) ? boot.fb_width / w : boot.fb_height / (h * ya);
  kprintf("vga: mode %02xh for session %d (%ux%u on the framebuffer)\n", (unsigned)mode, owner, w * xs, h * ya * xs);
  return 1;
}

void vga_leave(void)
{
  int i;

  if (!active)
    return;
  active = 0;
  planar = 0;
  ega = 0;
  ports(0);
  for (i = 0; i < VGA_PAGES; i++)
    map_page(VGA_LIN + (uint32_t)i * 4096, VGA_LIN + (uint32_t)i * 4096, 7);
}

/* the picture onto the framebuffer (from the timer tick) */
void vga_tick(void)
{
  uint32_t *fb = (uint32_t *)FB_VIRT, pitch = boot.fb_pitch, xs, ys, ya, x0, y0, x, y, k, now;
  uint32_t h = H, start = 0, rowbytes = W / 8;
  const uint8_t *src = (const uint8_t *)VGA_LIN;
  uint32_t lut[16];

  if (!active || vm_current() != owner || !vm_has_focus())
    return;
  now = (uint32_t)mdvmm_ms();
  if (last_ms && now - last_ms < 30)
    return;
  if (ega && !dirty && !pal_dirty && shown_h)
    return;                             /* nothing new to show */
  last_ms = now ? now : 1;
  if (planar && !ega)
  {
    /* the height: the last displayed line, by the lines a row is shown for */
    uint32_t lines = (crtc[0x12] | (uint32_t)(crtc[0x07] & 0x02) << 7 | (uint32_t)(crtc[0x07] & 0x40) << 3) + 1;
    uint32_t per_row = ((crtc[0x09] & 0x1f) + 1) * (crtc[0x09] & 0x80 ? 2 : 1);
    h = lines / per_row;
    if (h < 100 || h > 600)
      h = H;
  }
  if (planar)
  {
    start = (uint32_t)crtc[0x0c] << 8 | crtc[0x0d];
    rowbytes = crtc[0x13] ? crtc[0x13] * 2u : W / 8;
  }
  ya = vmode == 0x0e ? 2 : 1;           /* 640x200: pixels twice as high as wide */
  xs = boot.fb_width / W < boot.fb_height / (h * ya) ? boot.fb_width / W : boot.fb_height / (h * ya);
  if (!xs)
    return;                             /* it does not fit */
  ys = xs * ya;
  if (h != shown_h || xs != shown_s)
  {
    fbcon_clear();                      /* another size: what was around it goes */
    shown_h = h;
    shown_s = xs;
  }
  dirty = 0;
  pal_dirty = 0;
  for (k = 0; k < 16; k++)
    lut[k] = pal[attr_colour((int)k)];
  x0 = (boot.fb_width - W * xs) / 2;
  y0 = (boot.fb_height - h * ys) / 2;
  for (y = 0; y < h; y++)
  {
    uint32_t *row = fb + (y0 + y * ys) * pitch + x0, *p = row;
    uint32_t line = start + y * rowbytes;
    if (ega)
      for (x = 0; x < W / 8; x++)
      {
        uint32_t b0 = PLANE(0, line + x), b1 = PLANE(1, line + x), b2 = PLANE(2, line + x), b3 = PLANE(3, line + x);
        int bit;
        for (bit = 7; bit >= 0; bit--)
        {
          uint32_t c = lut[((b0 >> bit) & 1) | ((b1 >> bit) & 1) << 1 | ((b2 >> bit) & 1) << 2 | ((b3 >> bit) & 1) << 3];
          for (k = 0; k < xs; k++)
            *p++ = c;
        }
      }
    else
      for (x = 0; x < W; x++)
      {
        uint32_t c = pal[planar ? PLANE(x & 3, line + (x >> 2)) : src[y * W + x]];
        for (k = 0; k < xs; k++)
          *p++ = c;
      }
    for (k = 1; k < ys; k++)
      memcpy(row + k * pitch, row, W * xs * 4);
  }
}

/* a port of the display card, read or written by a V86 program (through
   the I/O bitmap). 1 if it is one of the monitor's. */
int vga_port_out(uint16_t port, int size, uint32_t v)
{
  if (!active || port < 0x3c0 || port > 0x3da || (port > 0x3cf && port != 0x3d4 && port != 0x3d5 && port != 0x3da))
    return 0;
  if (size != 1 && port != 0x3c0)
  {
    /* index and data in one word, as programs write the sequencer, the
       graphics and the CRT controller */
    vga_port_out(port, 1, v & 0xff);
    vga_port_out((uint16_t)(port + 1), 1, (v >> 8) & 0xff);
    return 1;
  }
  switch (port)
  {
    case 0x3c0:                         /* attribute controller: index, then data */
      if (!attr_flip)
        attr_idx = (uint8_t)v;
      else
      {
        attr[attr_idx & 31] = (uint8_t)v;
        dirty = 1;
      }
      attr_flip = !attr_flip;
      break;
    case 0x3c4: seq_idx = (uint8_t)(v & 7); break;
    case 0x3c5:
      seq[seq_idx] = (uint8_t)v;
      if (seq_idx == 4 && !ega)
        set_planar(!(v & 8));
      break;
    case 0x3ce: gc_idx = (uint8_t)(v & 15); break;
    case 0x3cf: gc[gc_idx] = (uint8_t)v; break;
    case 0x3d4: crtc_idx = (uint8_t)(v & 31); break;
    case 0x3d5:
      crtc[crtc_idx] = (uint8_t)v;
      dirty = 1;
      break;
    case 0x3c7:
      ridx = (int)(v & 255);
      rsub = 0;
      dac_reading = 1;
      break;
    case 0x3c8:
      widx = (int)(v & 255);
      wsub = 0;
      dac_reading = 0;
      break;
    case 0x3c9:
      wcomp[wsub++] = (uint8_t)v;
      if (wsub == 3)
      {
        set_dac(widx, wcomp[0], wcomp[1], wcomp[2]);
        widx = (widx + 1) & 255;
        wsub = 0;
      }
      break;
  }
  return 1;
}

static uint8_t status(void)
{
  /* vertical retrace comes and goes, so that loops that wait for either go on */
  return (status_reads++ >> 3) & 1 ? 0x09 : 0x00;
}

int vga_port_in(uint16_t port, int size, uint32_t *v)
{
  if (!active || port < 0x3c0 || port > 0x3da || (port > 0x3cf && port != 0x3d4 && port != 0x3d5 && port != 0x3da))
    return 0;
  *v = 0;
  if (size != 1)
    return 1;
  switch (port)
  {
    case 0x3c0: *v = attr_idx; break;
    case 0x3c1: *v = attr[attr_idx & 31]; break;
    case 0x3c4: *v = seq_idx; break;
    case 0x3c5: *v = seq[seq_idx]; break;
    case 0x3ce: *v = gc_idx; break;
    case 0x3cf: *v = gc[gc_idx]; break;
    case 0x3d4: *v = crtc_idx; break;
    case 0x3d5: *v = crtc[crtc_idx]; break;
    case 0x3cc: *v = 0x63; break;       /* miscellaneous output */
    case 0x3c7: *v = 3; break;          /* DAC state: ready for writes */
    case 0x3c8: *v = (uint32_t)widx; break;
    case 0x3c6: *v = 0xff; break;
    case 0x3c9:
      *v = dac[ridx][rsub++];
      if (rsub == 3)
      {
        ridx = (ridx + 1) & 255;
        rsub = 0;
      }
      break;
    case 0x3da:
      *v = status();
      attr_flip = 0;                    /* the attribute controller takes an index next */
      break;
  }
  return 1;
}

/* Debug exception in a DPMI client: an I/O breakpoint on the card's
   registers? The instruction is done: an OUT is taken note of, an IN gets
   the monitor's value. Port, size and direction are read from the
   instruction before EIP (code[-1]; at a REP OUTSB in progress EIP is still
   at the instruction; code32: a 32 bit code segment). 1 if the exception
   was the monitor's. */
int vga_debug(struct frame *f, const uint8_t *code, const uint8_t *esi_byte, int code32)
{
  uint8_t op = code[-1], op2 = code[-2];
  uint32_t dr6, v;
  uint16_t port;
  int in, size = 1, outs = 0, known = 1;

  if (!active)
    return 0;
  __asm__("mov %%dr6, %0" : "=r"(dr6));
  if (dr6 & 0xc000)
    return 0;                           /* single step, task switch: the client's */
  __asm__ volatile("mov %0, %%dr6" :: "r"(dr6 & ~15u));
  if (code[0] == 0x6e || (code[0] == 0xf3 && code[1] == 0x6e) || op == 0x6e)
  {
    outs = 1;
    in = 0;
    port = (uint16_t)f->edx;
  }
  else if (op >= 0xec && op <= 0xef)    /* IN/OUT with DX */
  {
    in = op < 0xee;
    if (op & 1)
      size = (code32 != (op2 == 0x66)) ? 4 : 2;
    port = (uint16_t)f->edx;
  }
  else if (op2 >= 0xe4 && op2 <= 0xe7)  /* IN/OUT with a port number */
  {
    in = op2 < 0xe6;
    if (op2 & 1)
      size = (code32 != (code[-3] == 0x66)) ? 4 : 2;
    port = op;
  }
  else
  {
    known = 0;
    in = 0;
    port = 0;
  }
  if (known && in)
  {
    if (vga_port_in(port, 1, &v))
      *(uint8_t *)&f->eax = (uint8_t)v;
    if (size > 1 && vga_port_in((uint16_t)(port + 1), 1, &v))
      *((uint8_t *)&f->eax + 1) = (uint8_t)v;
  }
  else if (known)
    vga_port_out(port, size > 1 ? 2 : 1, outs ? *esi_byte : f->eax & 0xffff);
  /* The trap flag set without a single step reported: not the client's
     doing (seen with QEMU, which hands over wrong flags with an IN on a
     breakpoint port); with it the next instruction would trap. */
  if ((f->eflags & EFL_TF) && !(dr6 & 0x4000))
    f->eflags &= ~EFL_TF;
  return 1;                             /* (also one with nothing to say: not the client's) */
}

/* ---------------------------------------------------------------- */
/* INT 10h in the graphics modes                                    */

extern const uint8_t font8x16[4096];

static uint32_t char_h(void)
{
  return H == 200 ? 8 : H == 350 ? 14 : 16;
}

/* line r of a character: the 8x16 font, for 14 lines without its first and
   last one, for 8 lines two of its lines in one */
static uint8_t glyph_row(uint8_t ch, uint32_t r)
{
  const uint8_t *g = font8x16 + ch * 16;

  switch (char_h())
  {
    case 8: return g[r * 2] | g[r * 2 + 1];
    case 14: return g[r + 1];
    default: return g[r];
  }
}

static void put_pixel(uint32_t x, uint32_t y, uint8_t c)
{
  if (x >= W || y >= H)
    return;
  if (ega)
  {
    uint32_t off = y * (W / 8) + x / 8;
    uint8_t m = (uint8_t)(0x80 >> (x & 7));
    int p;
    for (p = 0; p < 4; p++)
      if (c & 0x80)                     /* XOR with what is there */
        PLANE(p, off) ^= (c >> p) & 1 ? m : 0;
      else
        PLANE(p, off) = (uint8_t)((PLANE(p, off) & ~m) | ((c >> p) & 1 ? m : 0));
    dirty = 1;
  }
  else if (!planar)
    *(uint8_t *)(VGA_LIN + y * W + x) = c;
}

static uint8_t get_pixel(uint32_t x, uint32_t y)
{
  if (x >= W || y >= H)
    return 0;
  if (ega)
  {
    uint32_t off = y * (W / 8) + x / 8;
    int bit = 7 - (int)(x & 7);
    return (uint8_t)(((PLANE(0, off) >> bit) & 1) | ((PLANE(1, off) >> bit) & 1) << 1 |
                     ((PLANE(2, off) >> bit) & 1) << 2 | ((PLANE(3, off) >> bit) & 1) << 3);
  }
  return planar ? 0 : *(uint8_t *)(VGA_LIN + y * W + x);
}

/* a character at a text position: its colour on the background 0 (bit 7
   of the colour in the 16 colour modes: XOR) */
static void draw_char(uint32_t col, uint32_t row, uint8_t ch, uint8_t colour)
{
  uint32_t r, x, ch_h = char_h();

  if (col >= W / 8 || row >= H / ch_h || (planar && !ega))
    return;
  for (r = 0; r < ch_h; r++)
  {
    uint8_t bits = glyph_row(ch, r);
    uint32_t y = row * ch_h + r;
    if (ega)
    {
      uint32_t off = y * (W / 8) + col;
      int p;
      for (p = 0; p < 4; p++)
        if (colour & 0x80)
          PLANE(p, off) ^= (colour >> p) & 1 ? bits : 0;
        else
          PLANE(p, off) = (colour >> p) & 1 ? bits : 0;
    }
    else
      for (x = 0; x < 8; x++)
        *(uint8_t *)(VGA_LIN + y * W + col * 8 + x) = bits & (0x80 >> x) ? colour : 0;
  }
  dirty = 1;
}

/* text lines r0..r1, columns c0..c1, moved by n lines (0: all), up or
   down; what becomes free gets the colour fill */
static void scroll_text(uint32_t r0, uint32_t c0, uint32_t r1, uint32_t c1, uint32_t n, int up, uint8_t fill)
{
  uint32_t ch_h = char_h(), rows = H / ch_h, cols = W / 8, y0, y1, dy, y, i, width, unit = ega ? 1 : 8;
  int p;

  if (planar && !ega)
    return;
  if (r1 >= rows)
    r1 = rows - 1;
  if (c1 >= cols)
    c1 = cols - 1;
  if (r0 > r1 || c0 > c1)
    return;
  y0 = r0 * ch_h;
  y1 = (r1 + 1) * ch_h;                 /* past the last pixel line */
  dy = n == 0 || n > r1 - r0 + 1 ? y1 - y0 : n * ch_h;
  width = (c1 - c0 + 1) * unit;
  for (i = 0; i < y1 - y0; i++)
  {
    uint32_t from;
    int blank;
    y = up ? y0 + i : y1 - 1 - i;
    blank = up ? y + dy >= y1 : y < y0 + dy;
    from = up ? y + dy : y - dy;
    if (ega)
      for (p = 0; p < 4; p++)
      {
        uint8_t *d = &PLANE(p, y * cols + c0);
        if (blank)
          memset(d, (fill >> p) & 1 ? 0xff : 0, width);
        else
          memcpy(d, &PLANE(p, from * cols + c0), width);
      }
    else
    {
      uint8_t *d = (uint8_t *)(VGA_LIN + y * W + c0 * 8);
      if (blank)
        memset(d, fill, width);
      else
        memcpy(d, (uint8_t *)(VGA_LIN + from * W + c0 * 8), width);
    }
  }
  dirty = 1;
}

/* a character as on a teletype, at the cursor of page 0 (BIOS data area) */
static void teletype(uint8_t ch, uint8_t colour)
{
  uint8_t *cur = rm_ptr(0x40, 0x50);     /* column, row */
  uint32_t cols = W / 8, rows = H / char_h();

  serial_putc(ch);
  switch (ch)
  {
    case 7: return;
    case 8:
      if (cur[0])
        cur[0]--;
      return;
    case 13: cur[0] = 0; return;
    case 10: cur[1]++; break;
    default:
      draw_char(cur[0], cur[1], ch, colour);
      if (++cur[0] >= cols)
      {
        cur[0] = 0;
        cur[1]++;
      }
  }
  if (cur[1] >= rows)
  {
    scroll_text(0, 0, rows - 1, cols - 1, 1, 1, 0);
    cur[1] = (uint8_t)(rows - 1);
  }
}

/* INT 10h in a graphics mode. 1 if the function was done here. */
int vga_int10(struct frame *f)
{
  uint8_t ah = *((uint8_t *)&f->eax + 1), al = *(uint8_t *)&f->eax;
  uint16_t bx = (uint16_t)f->ebx, cx = (uint16_t)f->ecx, dx = (uint16_t)f->edx;
  uint8_t *p;
  int i;

  if (!active)
    return 0;
  switch (ah)
  {
    case 0x0c:                          /* write pixel */
      put_pixel(cx, dx, al);
      return 1;
    case 0x0d:                          /* read pixel */
      *(uint8_t *)&f->eax = get_pixel(cx, dx);
      return 1;
    case 0x0e:                          /* teletype, colour BL */
      teletype(al, (uint8_t)bx);
      return 1;
    case 0x09:                          /* CX times a character at the cursor, colour BL */
    case 0x0a:
      p = rm_ptr(0x40, 0x50);
      for (i = 0; i < cx; i++)
        draw_char((uint32_t)p[0] + (uint32_t)i, p[1], al, (uint8_t)bx);
      return 1;
    case 0x13:                          /* a string at DH, DL: ES:BP, CX characters */
    {
      const uint8_t *str = rm_ptr((uint16_t)f->es, (uint16_t)f->ebp);
      uint8_t *cur = rm_ptr(0x40, 0x50), col = cur[0], row = cur[1];
      cur[0] = (uint8_t)dx;
      cur[1] = (uint8_t)(dx >> 8);
      for (i = 0; i < cx; i++)
      {
        uint8_t ch = *str++, colour = (uint8_t)bx;
        if (al & 2)
          colour = *str++;
        teletype(ch, colour);
      }
      if (!(al & 1))
      {
        cur[0] = col;
        cur[1] = row;
      }
      return 1;
    }
    case 0x06:                          /* scroll a window up, down: AL lines, CH,CL - DH,DL */
    case 0x07:
      scroll_text(cx >> 8, cx & 255, dx >> 8, dx & 255, al, ah == 6, (uint8_t)(bx >> 8));
      return 1;
    case 0x08:                          /* read the character at the cursor: not known */
      f->eax &= ~0xffffu;
      return 1;
    case 0x0b:                          /* CGA palette, border */
      return 1;
    case 0x10:
      switch (al)
      {
        case 0x00:                      /* palette register BL = BH */
          attr[bx & 31] = (uint8_t)(bx >> 8);
          dirty = 1;
          return 1;
        case 0x01:                      /* border */
          attr[0x11] = (uint8_t)(bx >> 8);
          return 1;
        case 0x02:                      /* all 16 registers and the border from ES:DX */
          memcpy(attr, rm_ptr((uint16_t)f->es, dx), 16);
          attr[0x11] = *(const uint8_t *)rm_ptr((uint16_t)f->es, (uint16_t)(dx + 16));
          dirty = 1;
          return 1;
        case 0x07:                      /* read register BL */
          *((uint8_t *)&f->ebx + 1) = attr[bx & 31];
          return 1;
        case 0x08:
          *((uint8_t *)&f->ebx + 1) = attr[0x11];
          return 1;
        case 0x09:
          p = rm_ptr((uint16_t)f->es, dx);
          memcpy(p, attr, 16);
          p[16] = attr[0x11];
          return 1;
        case 0x10:                      /* set one colour: BX, DH red, CH green, CL blue */
          set_dac(bx, (uint8_t)(dx >> 8), (uint8_t)(cx >> 8), (uint8_t)cx);
          return 1;
        case 0x12:                      /* set colours BX.., CX of them, from ES:DX */
          p = rm_ptr((uint16_t)f->es, dx);
          for (i = 0; i < cx && bx + i < 256; i++)
            set_dac(bx + i, p[i * 3], p[i * 3 + 1], p[i * 3 + 2]);
          return 1;
        case 0x15:                      /* read one colour */
          *((uint8_t *)&f->edx + 1) = dac[bx & 255][0];
          f->ecx = (f->ecx & ~0xffffu) | (uint32_t)(dac[bx & 255][1] << 8 | dac[bx & 255][2]);
          return 1;
        case 0x17:                      /* read colours */
          p = rm_ptr((uint16_t)f->es, dx);
          for (i = 0; i < cx && bx + i < 256; i++)
            memcpy(p + i * 3, dac[bx + i], 3);
          return 1;
      }
      return 1;
  }
  return 0;
}
