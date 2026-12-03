/* The 16 colour VGA modes (tests/compat): 12h (640x480), 10h (640x350),
   0Dh (320x200), 0Eh (640x200) - four bit planes behind A000:0, written
   through the card's registers as programs of the time did. Built for real
   mode and for DOS/4GW. Per mode named on the command line (hex):
     - the upper third red: write mode 0 with set/reset
     - the middle third green: write mode 2
     - the lower third: plane 0 alone (map mask), colour 1; its palette
       register is set to 3Dh through the attribute controller: light magenta
     - a yellow stripe, the right half of the bytes 10-19 of every line:
       write mode 2 with a bit mask (the latches keep the left half)
     - a white line of 100 pixels in the middle through INT 10h AH=0Ch
     - "Hi" through INT 10h AH=0Eh in the second text line
     - read back: read mode 0 (a plane), read mode 1 (colour compare),
       INT 10h AH=0Dh
   "VGA: showing <mode>-<bits>" on the debug port tells the test to take
   its picture. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <conio.h>
#include <dos.h>
#include <i86.h>

#ifdef __386__
#define SCREEN ((volatile unsigned char *)0xA0000)
#define INT86 int386
#define RW(r) r.w
#else
#define SCREEN ((volatile unsigned char far *)MK_FP(0xA000, 0))
#define INT86 int86
#define RW(r) r.x
#endif

static void say(const char *s)
{
  for (; *s; s++)
    outp(0xe9, *s);
}

static unsigned long ticks(void)
{
  union REGS r;

  memset(&r, 0, sizeof(r));
  INT86(0x1a, &r, &r);
  return ((unsigned long)RW(r).cx << 16) | RW(r).dx;
}

static void gc(int index, int value)
{
  outp(0x3ce, index);
  outp(0x3cf, value);
}

static int one(int mode)
{
  union REGS r;
  unsigned w, h, rb, third, x, y;
  unsigned long t;
  unsigned i;
  int ok = 1, got, plane2, plane0, compare, pixel, cols;
  char line[40];
  unsigned char dummy;

  switch (mode)
  {
    case 0x0d: w = 320; h = 200; break;
    case 0x0e: w = 640; h = 200; break;
    case 0x10: w = 640; h = 350; break;
    default: mode = 0x12; w = 640; h = 480; break;
  }
  rb = w / 8;
  third = h / 3;
  memset(&r, 0, sizeof(r));
  RW(r).ax = (unsigned short)mode;
  INT86(0x10, &r, &r);
  memset(&r, 0, sizeof(r));
  r.h.ah = 0x0f;
  INT86(0x10, &r, &r);
  got = r.h.al;
  cols = r.h.ah;

  gc(0, 4);                             /* set/reset: red, for all planes */
  gc(1, 0x0f);
  for (i = 0; i < third * rb; i++)
    SCREEN[i] = 0;
  gc(1, 0);

  gc(5, 2);                             /* write mode 2: the byte is the colour */
  for (i = third * rb; i < 2 * third * rb; i++)
    SCREEN[i] = 2;
  gc(5, 0);

  outp(0x3c4, 2);                       /* plane 0 alone */
  outp(0x3c5, 1);
  for (i = 2 * third * rb; i < h * rb; i++)
    SCREEN[i] = 0xff;
  outp(0x3c5, 0x0f);
  inp(0x3da);                           /* its palette register: light magenta */
  outp(0x3c0, 1);
  outp(0x3c0, 0x3d);
  inp(0x3da);
  outp(0x3c0, 0x20);

  gc(5, 2);                             /* the stripe */
  gc(8, 0x0f);
  for (y = 0; y < h; y++)
    for (x = 10; x < 20; x++)
    {
      dummy = SCREEN[y * rb + x];       /* loads the latches */
      SCREEN[y * rb + x] = 14;
    }
  (void)dummy;
  gc(8, 0xff);
  gc(5, 0);

  for (x = 0; x < 100; x++)             /* the line */
  {
    memset(&r, 0, sizeof(r));
    RW(r).ax = 0x0c0f;
    RW(r).cx = (unsigned short)(w / 2 + x);
    RW(r).dx = (unsigned short)(h / 2);
    INT86(0x10, &r, &r);
  }
  memset(&r, 0, sizeof(r));             /* the text */
  r.h.ah = 0x02;
  RW(r).dx = 0x0101;
  INT86(0x10, &r, &r);
  for (i = 0; i < 2; i++)
  {
    memset(&r, 0, sizeof(r));
    RW(r).ax = (unsigned short)(0x0e00 | "Hi"[i]);
    RW(r).bx = 0x0007;
    INT86(0x10, &r, &r);
  }

  gc(4, 2);                             /* red is plane 2 */
  plane2 = SCREEN[(third / 2) * rb + 40 % rb + 30 % rb];
  plane2 = SCREEN[(third / 2) * rb + rb - 4];
  gc(4, 0);
  plane0 = SCREEN[(third / 2) * rb + rb - 4];
  gc(5, 8);                             /* read mode 1: which pixels are red? */
  gc(2, 4);
  gc(7, 0x0f);
  compare = SCREEN[(third / 2) * rb + rb - 4];
  gc(5, 0);
  memset(&r, 0, sizeof(r));
  r.h.ah = 0x0d;
  RW(r).cx = (unsigned short)(w / 2 + 50);
  RW(r).dx = (unsigned short)(h / 2);
  INT86(0x10, &r, &r);
  pixel = r.h.al;
  if (got != mode || cols != (int)(w / 8) || plane2 != 0xff || plane0 != 0 || compare != 0xff || pixel != 15)
    ok = 0;

  sprintf(line, "VGA: showing %02x-%u\r\n", mode, (unsigned)(sizeof(int) * 8));
  say(line);
  for (t = ticks(); ticks() - t < 55;)  /* three seconds */
    ;
  memset(&r, 0, sizeof(r));
  RW(r).ax = 0x0003;
  INT86(0x10, &r, &r);
  printf("ega: %u bit, mode %02Xh (%d columns), planes %02X/%02X, compare %02X, pixel %d: %s\n",
         (unsigned)(sizeof(int) * 8), got, cols, plane2, plane0, compare, pixel, ok ? "all ok" : "FAILED");
  return ok;
}

int main(int argc, char **argv)
{
  int i, ok = 1;

  for (i = 1; i < argc; i++)
    ok &= one((int)strtol(argv[i], NULL, 16));
  return !ok;
}
