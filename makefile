#
# FreeDOS Kernel - Make build
# Requires: GNU Make 4 or newer
#
# Host OS auto-detected: Linux/Unix, Windows (CMD/COMMAND) and DOS.
# On DOS uses DJGPP's make with DPMI resident such as HDPMI32 -r
# (Borland/Turbo C++ 3+ also need a 16-bit DPMI host, e.g. HDPMI16 -r;
# dosemu's own DPMI host serves both).
# Target compilers: Open Watcom (default), GCC-ia16, Borland/Turbo C, MSC;
# Borland/Turbo C and MSC on DOS only (or dosemu): COMPILER=tc2 (Turbo C
# 2.01), turbo (Turbo C++) or borland with TC_BASE/BC_BASE, msc (Visual
# C++ 1.5x) with MSC_BASE.
#
# QUICK START
#   make                     build everything with the defaults
#   make COMPILER=gcc        build with gcc-ia16 instead of Open Watcom
#   make XCPU=386 XFAT=16    build a 386 / FAT16 kernel
#   make debug=1 com=1       enable -DDEBUG and COM-port debug output
#   make help                show configuration + target list
#   make clean               remove intermediates, keep binaries + *.map/*.lst
#   make clobber             remove EVERYTHING generated
#
# =====================================================================

# =====================================================================
# User configuration: config.mak is optional, may be blank or not exist
# =====================================================================
-include config.mak

# =====================================================================
# Defaults for anything left blank/unset in config.mak
# =====================================================================
ifeq ($(COMPILER),)
  COMPILER := watcom
endif
ifeq ($(XCPU),)
  XCPU := 86
endif
ifeq ($(XFAT),)
  XFAT := 32
endif
ifeq ($(XNASM),)
  XNASM := nasm
endif
ifeq ($(LOADSEG),)
  LOADSEG := 0x60
endif
ifeq ($(BUILDROOT),)
  BUILDROOT := build
endif

# =====================================================================
# Host platform + shell command set detection
# =====================================================================
# PLATFORM is one of: windows | dos | linux  (override with PLATFORM=...)
ifeq ($(origin PLATFORM),undefined)
  ifeq ($(OS),Windows_NT)
    PLATFORM := windows
  else ifneq ($(or $(DJGPP),$(DJDIR)),)
    PLATFORM := dos
  else ifeq ($(OS),MSDOS)
    PLATFORM := dos
  else ifdef COMSPEC
    PLATFORM := dos
  else
    PLATFORM := linux
  endif
endif

# force 8.3 convention for DOS (don't assume LFN api used/available)
ifeq ($(PLATFORM),dos)
  USE_8DOT3:=1
endif

# GNU make for Windows runs recipes with any sh.exe it finds on PATH (Git
# for Windows, MSYS2, Cygwin) instead of cmd.exe; the commands below are
# cmd's, so ask for cmd explicitly
ifeq ($(PLATFORM),windows)
  SHELL := cmd.exe
endif

ifeq ($(filter $(PLATFORM),windows dos),$(PLATFORM))
  # ---- DOS / Windows command.com / cmd.exe family ----
  SEP     := $(strip \)
  # (MS-DOS del has no /q; it asks only for *.*)
  RM      := del$(if $(filter windows,$(PLATFORM)), /q)
  RMDIR   := rmdir /s /q
  CP      := copy /y
  MKDIR   := mkdir
  TOUCH   := type nul >
  NULL    := nul
  fixpath  = $(subst /,$(SEP),$1)
else
  # ---- Unix-like family (Linux, *BSD, macOS) ----
  SEP     := /
  RM      := rm -f
  RMDIR   := rm -rf
  CP      := cp -f
  MKDIR   := mkdir -p
  TOUCH   := touch
  NULL    := /dev/null
  fixpath  = $1
endif

# COMMAND.COM's del takes one file: one command per file on DOS
ifeq ($(PLATFORM),dos)
  rm_files = $(foreach f,$1,-$(RM) $(call fixpath,$f)$(NL))
else
  rm_files = -$(RM) $(call fixpath,$1)
endif

# use response file on DOS due to command line character limits
ifeq ($(PLATFORM),dos)
  run_rsp = $(file >$2,$3)$1 @$(call fixpath,$2)
else
  run_rsp = $1 $3
endif

# =====================================================================
# Normalise + validate the compiler selection
# =====================================================================
ifeq ($(COMPILER),gcc-ia16)
  override COMPILER := gcc
endif
ifeq ($(COMPILER),msvc)
  override COMPILER := msc
endif
ifeq ($(COMPILER),turbo)
  override COMPILER := borland
  USE_TURBO := 1
endif
ifeq ($(COMPILER),tc2)
  override COMPILER := borland
  USE_TURBO := 1
endif

ifeq ($(filter $(COMPILER),watcom gcc borland msc),)
  $(error Unknown COMPILER "$(COMPILER)" - must be watcom, gcc, borland or msc)
endif
ifeq ($(filter $(XCPU),86 186 286 386),)
  $(error XCPU must be one of 86 186 286 386 (got "$(XCPU)"))
endif
ifeq ($(filter $(XFAT),16 32),)
  $(error XFAT must be 16 or 32 (got "$(XFAT)"))
endif

# =====================================================================
# Text helpers (needed to build linker response files)
# =====================================================================
EMPTY :=
SP    := $(EMPTY) $(EMPTY)
COMMA := ,
define NL


endef

# =====================================================================
# Common option toggles
# Enable from config.mak or the command line, e.g.  make debug=1 com=1
# =====================================================================
# accept either upper- or lower-case spellings for convenience
DEBUG   ?= $(debug)
PRINTF  ?= $(printf)
LFNAPI  ?= $(lfnapi)
WIN     ?= $(win)
COM     ?= $(com)
COMPORT ?= $(comport)

# deprecated as always done now
#LIST    ?= $(list)

ifeq ($(DEBUG),1)
  ALLCFLAGS += -DDEBUG
endif
ifeq ($(PRINTF),1)
  ALLCFLAGS += -DDEBUG_NEED_PRINTF
endif
ifeq ($(LFNAPI),1)
  ALLCFLAGS += -DWITHLFNAPI
endif
ifeq ($(WIN),1)
  ALLCFLAGS += -DWIN31SUPPORT
  NASMFLAGS += -DWIN31SUPPORT
else ifeq ($(WIN),0)
  ALLCFLAGS += -UWIN31SUPPORT
  NASMFLAGS += -UWIN31SUPPORT
endif
# COM-port debug output.  "com=N"
# (0=COM1 1=COM2 2=COM3) selects a specific port.
ifneq ($(strip $(COM)),)
  ALLCFLAGS += -DDEBUG_PRINT_COMPORT=$(COMPORT)
  NASMFLAGS += -DDEBUG_PRINT_COMPORT=$(COMPORT)
endif
# Free-form extra defines, e.g.  make DEFINES="-DDEBUG_FINDFIRST"
ifneq ($(strip $(DEFINES)),)
  ALLCFLAGS += $(DEFINES)
endif

# =====================================================================
# CPU / FAT feature macros
# =====================================================================
ifeq ($(XCPU),186)
  ALLCFLAGS += -DI186
endif
ifeq ($(XCPU),286)
  ALLCFLAGS += -DI186
endif
ifeq ($(XCPU),386)
  ALLCFLAGS += -DI386
  NASMFLAGS += -DI386
endif
ifeq ($(XFAT),32)
  ALLCFLAGS += -DWITHFAT32
  NASMFLAGS += -DWITHFAT32
endif

# =====================================================================
# Directory layout
# =====================================================================
BIN   := bin
# Note add "| $(BIN)" to dependency list to ensure dir exists
#      but not forcing rebuild if it or files within change timestamps
HDR   := hdr
ifeq ($(USE_8DOT3),1)
  # Define lookup tables (note our values are lowercase!)
  map_compiler_watcom    := w
  ifeq ($(USE_TURBO),1)
    map_compiler_borland := t
  else
    map_compiler_borland := b
  endif
  map_compiler_gcc       := g
  map_compiler_msc       := m
  map_platform_dos       := d
  map_platform_windows   := w
  map_platform_linux     := l
  # convert to single char version for 8.3 mappings
  COMPILER_83 := $(map_compiler_$(COMPILER))
  PLATFORM_83 := $(map_platform_$(PLATFORM))

  BUILD := $(BUILDROOT)/$(COMPILER_83)c$(XCPU)$(XFAT)$(PLATFORM_83)
else
  BUILD := $(BUILDROOT)/$(COMPILER)-x$(XCPU)-f$(XFAT)-$(PLATFORM)
endif

OBJ_UTILS   := $(BUILD)/utils
OBJ_LIB     := $(BUILD)/lib
OBJ_DRIVERS := $(BUILD)/drivers
OBJ_BOOT    := $(BUILD)/boot
OBJ_KERNEL  := $(BUILD)/kernel

# =====================================================================
# Per-compiler configuration blocks
# --------------------------------------------------------------------
# Each unique tool chain defines:
#   KPREFIX            kernel filename prefix (kwc/kgc/kbc/ktc/kms)
#   TARGETOPT          CPU code-generation switch
#   OBJFMT/NASM_DEFINE NASM object format + compiler symbol
#   KERNEL_CFLAGS      C flags for normal (HMA_TEXT) kernel objects
#   KERNEL_INITCFLAGS  C flags for INIT_TEXT kernel objects
#   compile_c          $(call compile_c,SRC,OBJ,EXTRA)
#   compile_c_tiny     $(call compile_c_tiny,SRC,OBJ,EXTRA)   (sys.com)
#   compile_host       $(call compile_host,SRC,EXE)  build-host helper exe
#   make_lib           $(call make_lib,LIB,OBJS)
#   init_patch         $(call init_patch,OBJ)   (INIT-segment fixup)
#   link_com           $(call link_com,OBJS,OUT) tiny-model .COM link
#   LINK_KERNEL_RECIPE canned recipe that links kernel.exe
# =====================================================================

# --------------------------- Open Watcom (default) -------------------
ifeq ($(COMPILER),watcom)
  KPREFIX := kwc

  ifeq ($(origin WATCOM),undefined)
    ifeq ($(PLATFORM),linux)
      WATCOM := $(HOME)/watcom
    else
      WATCOM := C:/WATCOM
    endif
  endif
  export WATCOM
  # Help Watcom find its binaries + headers without extra shell setup.
  ifeq ($(PLATFORM),linux)
    export PATH := $(WATCOM)/binl64:$(WATCOM)/binl:$(PATH)
    export INCLUDE := $(WATCOM)/h:$(INCLUDE)
  else ifeq ($(PLATFORM),windows)
    export PATH := $(call fixpath,$(WATCOM)/binnt64);$(call fixpath,$(WATCOM)/binnt);$(PATH)
    export INCLUDE := $(call fixpath,$(WATCOM)/h);$(call fixpath,$(WATCOM)/h/nt);$(INCLUDE)
  else
    export PATH := $(call fixpath,$(WATCOM)/binw);$(PATH)
    export INCLUDE := $(call fixpath,$(WATCOM)/h);$(INCLUDE)
  endif

  TARGETOPT := -0
  ifeq ($(XCPU),186)
    TARGETOPT := -1
  endif
  ifeq ($(XCPU),286)
    TARGETOPT := -2
  endif
  ifeq ($(XCPU),386)
    TARGETOPT := -3
  endif

  OBJFMT      := obj
  NASM_DEFINE := WATCOM

  # -os favor size  -s no stack checks  -e1 stop after 1 errors  -j signed
  # char  -zl no default-lib refs  -zp1 pack 1  -wx max warn  -we warn=err
  # -zgf -zff GS and FS float: the compiler may use them as scratch segment
  # registers (386+ only)  -r save/restore seg regs.
  WC_KERNEL_BASE    := -zq $(TARGETOPT) -I$(HDR) $(ALLCFLAGS) \
	               -os -s -e1 -j -zl -zp1 -wx -we -zgf -zff -r
  KERNEL_CFLAGS     := $(WC_KERNEL_BASE) -ntHMA_TEXT
  KERNEL_INITCFLAGS := $(WC_KERNEL_BASE) -ntINIT_TEXT -gTGROUP -ndI

  # Tiny-model flags for the small DOS helper programs (sys.com).
  GEN_CFLAGS := -zq -zp1 -os -s -we -e3 -wx -bt=DOS
  TINY       := -mt

# -d1 add line# debug info, followed by wdis command to generate lst file
  define compile_c
$(call run_rsp,wcc,$(basename $2).rsp,$3 -fo=$(call fixpath,$2) $(call fixpath,$1) -d1)
wdis -l -s $(call fixpath,$(dir $2))$(notdir $(basename $1)).obj
  endef
  # Use wcc and wlink directly instead of wcl -mt to support response files
  compile_c_tiny = $(call run_rsp,wcc,$(basename $2).rsp,$(GEN_CFLAGS) -ms $3 -fo=$(call fixpath,$2) $(call fixpath,$1))
  # $(call wlink_exe,SYSTEM,OBJS,OUT): link OUT with a directive file OUT.lnk
  define wlink_exe
$(file >$(basename $3).lnk,system $1)
$(file >>$(basename $3).lnk,option quiet)
$(file >>$(basename $3).lnk,file $(subst $(SP),$(COMMA),$(strip $(call fixpath,$2))))
$(file >>$(basename $3).lnk,name $(call fixpath,$3))
wlink @$(call fixpath,$(basename $3).lnk)
  endef
  link_com       = $(call wlink_exe,com,$1,$2)
  init_patch     = @echo Watcom: no init patch needed for $1 >$(NULL)
  make_lib       = $(call run_rsp,wlib,$(basename $1).rsp,-q -b -n $(call fixpath,$1) $(addprefix +,$(call fixpath,$2)))

  # Host-native helper programs (used as part of the build process).
  # Note: weird $(patsubst %/,%,$(dir $2)) is to strip / from end of path which get 
  # switched to \ and then in usage becomes "blah\ -blah" so escapes the space between args breaking both
  ifeq ($(PLATFORM),linux)
    compile_host = wcl386 -zq -bcl=linux -I$(HDR) -fo=$(call fixpath,$(patsubst %/,%,$(dir $2))) -fe=$(call fixpath,$2) $(call fixpath,$1)
  else ifeq ($(PLATFORM),windows)
    compile_host = wcl386 -zq -bcl=nt -I$(HDR) -fo=$(call fixpath,$(patsubst %/,%,$(dir $2))) -fe=$(call fixpath,$2) $(call fixpath,$1)
  else
    # DOS: compact model (exeflat holds the whole kernel image)
    define compile_host
$(call run_rsp,wcc,$(basename $2).rsp,$(GEN_CFLAGS) -mc -I$(HDR) -fo=$(call fixpath,$(basename $2).obj) $(call fixpath,$1))
$(call wlink_exe,dos,$(basename $2).obj,$2)
    endef
  endif

  # wlink reads a response file, regenerated every link with $(file ...).
  LNK_FILE  := $(OBJ_KERNEL)/$(KPREFIX)$(XCPU)$(XFAT).lnk
  WC_KLIBS   = $(OBJ_DRIVERS)/device.lib $(LIB_LIBM) $(KERNEL_SUBLIBS)
  wc_objlist = $(subst $(SP),$(COMMA),$(strip $(call fixpath,$(KERNEL_OBJS))))
  define LINK_KERNEL_RECIPE
	$(file >$(LNK_FILE),debug all)
	$(file >>$(LNK_FILE),format dos)
	$(file >>$(LNK_FILE),option quiet,map=$(call fixpath,$(OBJ_KERNEL)/kernel.map),symfile,statics,verbose)
	$(file >>$(LNK_FILE),file $(wc_objlist))
	$(file >>$(LNK_FILE),$(addprefix library ,$(call fixpath,$(WC_KLIBS))))
	$(file >>$(LNK_FILE),name $(call fixpath,$(OBJ_KERNEL)/kernel.exe))
	wlink @$(call fixpath,$(LNK_FILE))
  endef
endif

# --------------------------- GCC ia16 --------------------------------
ifeq ($(COMPILER),gcc)
  KPREFIX := kgc

  ifneq ($(strip $(GCC_BASE)),)
    export PATH := $(GCC_BASE)/bin:$(PATH)
  endif

  TARGETOPT := -march=i8086
  ifeq ($(XCPU),186)
    TARGETOPT := -march=i80186
  endif
  ifeq ($(XCPU),286)
    TARGETOPT := -march=i80286
  endif
  ifeq ($(XCPU),386)
    TARGETOPT := -march=i80286
  endif

  OBJFMT      := elf
  NASM_DEFINE := gcc

  GCC_BASEFLAGS := -I./hdr $(TARGETOPT) -mcmodel=small -fleading-underscore \
	           -fno-common -fpack-struct -ffreestanding -fcall-used-es \
	           -mrtd -Wno-pointer-to-int-cast -Wno-pragmas -Werror -Os \
	           -fno-strict-aliasing -mfar-function-if-far-return-type \
	           $(ALLCFLAGS)
  KERNEL_CFLAGS     := $(GCC_BASEFLAGS)
  KERNEL_INITCFLAGS := $(GCC_BASEFLAGS)
  # sys.com
  GCC_TINY := -march=i8086 -mcmodel=tiny -Os -fno-strict-aliasing \
	      -fpack-struct -fcall-used-es -Wno-pointer-to-int-cast \
	      -Wno-pragmas -Wno-array-bounds -Werror

  compile_c      = ia16-elf-gcc $3 -c -o $2 $1
  compile_c_tiny = ia16-elf-gcc $(GCC_TINY) $3 -c -o $2 $1
  link_com       = ia16-elf-gcc $(GCC_TINY) -o $2 $1
  make_lib       = ia16-elf-ar crs $1 $2
  compile_host   = gcc -O2 -Wall -I$(HDR) -o $2 $1

  # rename INIT_TEXT objects so they don't collide at link time
  init_patch = ia16-elf-objcopy \
    --redefine-sym ___umodsi3=_init_umodsi3 \
    --redefine-sym ___udivsi3=_init_udivsi3 \
    --redefine-sym ___ashlsi3=_init_ashlsi3 \
    --redefine-sym ___lshrsi3=_init_lshrsi3 \
    --redefine-sym _printf=_init_printf \
    --redefine-sym _sprintf=_init_sprintf \
    --redefine-sym _execrh=_init_execrh \
    --redefine-sym _memcpy=_init_memcpy \
    --redefine-sym _fmemcpy=_init_fmemcpy \
    --redefine-sym _fmemset=_init_fmemset \
    --redefine-sym _fmemcmp=_init_fmemcmp \
    --redefine-sym _memcmp=_init_memcmp \
    --redefine-sym _memset=_init_memset \
    --redefine-sym _strchr=_init_strchr \
    --redefine-sym _strcpy=_init_strcpy \
    --redefine-sym _fstrcpy=_init_fstrcpy \
    --redefine-sym _strlen=_init_strlen \
    --redefine-sym _fstrlen=_init_fstrlen \
    --redefine-sym _open=_init_DosOpen $1

  WC_KLIBS = $(OBJ_DRIVERS)/device.lib $(LIB_LIBM) $(KERNEL_SUBLIBS)
  define LINK_KERNEL_RECIPE
	ia16-elf-gcc -mcmodel=small -T kernel/kernel.ld -Wl,-Map,$(OBJ_KERNEL)/kernel.map \
	  -nostdlib -o $(OBJ_KERNEL)/kernel.exe $(KERNEL_OBJS) $(WC_KLIBS)
  endef
endif

# --------------------------- Borland / Turbo C -----------------------
# DOS-hosted (make on DOS or in dosemu).  TC_BASE (COMPILER=turbo or tc2)
# or BC_BASE (COMPILER=borland) is the compiler's install directory, e.g.
# TC_BASE=C:\TC201: Turbo C 2.01 keeps tcc.exe there, the others in bin\.
#   Turbo C 2.01        COMPILER=tc2 (or turbo)   kernel ktc*.sys
#   Turbo C++ 1.01, 3.0 COMPILER=turbo            kernel ktc*.sys
#   Borland C++ 3.1, 4.5 COMPILER=borland         kernel kbc*.sys
ifeq ($(COMPILER),borland)
  ifeq ($(USE_TURBO),1)
    KPREFIX := ktc
    BCC := tcc
    BORLAND_BASE := $(subst \,/,$(TC_BASE))
  else
    KPREFIX := kbc
    BCC := bcc
    BORLAND_BASE := $(subst \,/,$(BC_BASE))
  endif
  ifeq ($(strip $(BORLAND_BASE)),)
    $(error set $(if $(USE_TURBO),TC_BASE,BC_BASE) to the compiler's directory, e.g. $(if $(USE_TURBO),TC_BASE=C:\TC201,BC_BASE=C:\BC31))
  endif
  BORLAND_BASE := $(patsubst %/,%,$(BORLAND_BASE))
  # Turbo C 2.01: tcc.exe in the base directory, not in bin
  ifneq ($(wildcard $(BORLAND_BASE)/bin/$(BCC).exe),)
    BORLAND_BIN := $(BORLAND_BASE)/bin
  else
    BORLAND_BIN := $(BORLAND_BASE)
    TC2 := 1
  endif
  BORLAND_LIB := $(BORLAND_BASE)/lib
  export PATH := $(call fixpath,$(BORLAND_BIN));$(PATH)

  # Turbo C 2.01 knows -1 (186) only, Turbo C++ up to -2 (286)
  TARGETOPT := -1-
  ifeq ($(XCPU),186)
    TARGETOPT := -1
  endif
  ifeq ($(XCPU),286)
    TARGETOPT := $(if $(TC2),-1,-2)
  endif
  ifeq ($(XCPU),386)
    TARGETOPT := $(if $(TC2),-1,$(if $(USE_TURBO),-2,-3))
  endif

  OBJFMT      := obj
  NASM_DEFINE := borland

  # kernel/turboc.cfg: -f- -ff- no floating point; -O -Z -d jump/register
  # optimisation, merged strings; -k- no standard stack frame; -vi- no
  # inlining; -p Pascal calls; the -D's select hdr/portab.h's configuration.
  # Turbo C searches the current directory, not the source's, for
  # #include "..." files: hence -Ikernel.
  BCC_INC       := -I$(call fixpath,$(BORLAND_BASE)/include)
  BCC_BASEFLAGS := $(TARGETOPT) -f- -ff- -O -Z -d -k- -vi- -wpro -weas -wpre \
		   -p -I$(HDR) -Ikernel $(BCC_INC) -D__STDC__=0 -DKERNEL -DI86 \
		   -DPROTO -DASMSUPT $(ALLCFLAGS)
  KERNEL_CFLAGS     := $(BCC_BASEFLAGS) -zCHMA_TEXT
  KERNEL_INITCFLAGS := $(BCC_BASEFLAGS) -zCINIT_TEXT -zDIB -zRID -zTID \
		       -zBIB -zGI_GROUP -zSI_GROUP
  BCC_TINY := -mt -a- -k- -f- -ff- -O -Z -d $(BCC_INC)

  # $(call bcc,OPTIONS,SOURCE,RSP): the options in a response file, or
  # for Turbo C 2.01 (no response files) in TURBOC.CFG in the current
  # directory, which tcc reads instead of the one beside tcc.exe.
  ifeq ($(TC2),1)
    bcc = $(file >TURBOC.CFG,$(subst $(SP),$(NL),$(strip $1)))$(BCC) $2
  else
    bcc = $(call run_rsp,$(BCC),$3,$1 $2)
  endif
  compile_c      = $(call bcc,$3 -c -o$(call fixpath,$2),$(call fixpath,$1),$(basename $2).rsp)
  compile_c_tiny = $(call bcc,$(BCC_TINY) $3 -c -o$(call fixpath,$2),$(call fixpath,$1),$(basename $2).rsp)
  # $(call tlink,OPTIONS,OBJS,OUT,LIBS): link with a tlink response file
  define tlink
$(file >$(basename $3).lnk,$(subst $(SP),+$(NL),$(strip $(call fixpath,$2))))
$(file >>$(basename $3).lnk,$(call fixpath,$3))
$(file >>$(basename $3).lnk,$(call fixpath,$(basename $3).map))
$(file >>$(basename $3).lnk,$(call fixpath,$4))
tlink $1 @$(call fixpath,$(basename $3).lnk)
  endef
  link_com       = $(call tlink,/t /c /m,$(BORLAND_LIB)/c0t.obj $1,$2,$(BORLAND_LIB)/cs.lib)
  # tlib response file: one +module per line, & continues
  define make_lib
$(file >$(basename $1).rsp,$(subst $(SP), &$(NL),$(addprefix +,$(call fixpath,$2))))
tlib $(call fixpath,$1) @$(call fixpath,$(basename $1).rsp)
  endef
  # build-host helpers: compact model (exeflat holds the whole kernel)
  define compile_host
$(call bcc,-mc -c $(BCC_INC) -I$(HDR) -o$(call fixpath,$(basename $2).obj),$(call fixpath,$1),$(basename $2).rsp)
$(call tlink,/c /m,$(BORLAND_LIB)/c0c.obj $(basename $2).obj,$2,$(BORLAND_LIB)/cc.lib)
  endef
  init_patch     = @echo Borland: no init patch needed for $1 >$(NULL)

  # math helpers from the C library (see lib/ below); Turbo C 2.01 names
  # them differently
  MATH_CLIB := $(BORLAND_LIB)/cs.lib
  ifeq ($(TC2),1)
    MATH_MODS := LDIV LXMUL LURSH LLSH LRSH
  else
    MATH_MODS := H_LDIV H_LLSH H_LURSH F_LXMUL
  endif
  math_extract = tlib $(call fixpath,$(MATH_CLIB)) $(addprefix *,$(MATH_MODS))

  WC_KLIBS = $(OBJ_DRIVERS)/device.lib $(LIB_LIBM) $(KERNEL_SUBLIBS)
  define LINK_KERNEL_RECIPE
	$(call tlink,/m/c/s/l,$(KERNEL_OBJS),$(OBJ_KERNEL)/kernel.exe,$(WC_KLIBS))
  endef
endif

# --------------------------- Microsoft C -----------------------------
# Microsoft C/C++ 8 (Visual C++ 1.5x), DOS-hosted (make on DOS or in
# dosemu); MSC_BASE is its install directory, e.g. MSC_BASE=C:\MSVC
# Earlier CLs take no @response files.
ifeq ($(COMPILER),msc)
  KPREFIX := kms
  override MSC_BASE := $(patsubst %/,%,$(subst \,/,$(MSC_BASE)))
  ifeq ($(strip $(MSC_BASE)),)
    $(error set MSC_BASE to the compiler's directory, e.g. MSC_BASE=C:\MSVC)
  endif
  export PATH := $(call fixpath,$(MSC_BASE)/bin);$(PATH)
  export INCLUDE := $(call fixpath,$(MSC_BASE)/include)
  export LIB := $(call fixpath,$(MSC_BASE)/lib)

  TARGETOPT := -G0
  ifeq ($(XCPU),186)
    TARGETOPT := -G1
  endif
  ifeq ($(XCPU),286)
    TARGETOPT := -G2
  endif
  ifeq ($(XCPU),386)
    TARGETOPT := -G3
  endif

  OBJFMT      := obj
  # hdr/stacks.inc tests MSCL8
  NASM_DEFINE := MSCL8

  # mscl8.mak: -Zl no default library; -Gr fastcall; -f- no floating
  # point; -Gs no stack probes; -Ob1 -OV4 inline __inline functions;
  # -Gy function-level linking; -Oe register allocation; -Zp1 packing
  MSC_BASEFLAGS     := -I$(HDR) -Ikernel $(TARGETOPT) $(ALLCFLAGS) -nologo \
		       -Zl -WX -Gr -f- -Os -Gs -Ob1 -OV4 -Gy -Oe -Zp1
  KERNEL_CFLAGS     := $(MSC_BASEFLAGS) -NTHMA_TEXT
  KERNEL_INITCFLAGS := $(MSC_BASEFLAGS) -NTINIT_TEXT
  MSC_TINY := -nologo -AT -Os -Zp1

  compile_c      = $(call run_rsp,cl,$(basename $2).rsp,$3 -c -Fo$(call fixpath,$2) $(call fixpath,$1))
  compile_c_tiny = $(call run_rsp,cl,$(basename $2).rsp,$(MSC_TINY) $3 -c -Fo$(call fixpath,$2) $(call fixpath,$1))
  link_com       = $(call run_rsp,cl,$(basename $2).rsp,$(MSC_TINY) -Fe$(call fixpath,$2) $(call fixpath,$1))
  # $(call mslink,OPTIONS,OBJS,OUT,LIBS): link with a response file.
  # MSLINK picks another linker, e.g. C 7.00's real-mode LINK where the
  # DOS-extended LINK of Visual C++ 1.5x fails (it does in DOSBox-X)
  MSLINK ?= link
  define mslink
$(file >$(basename $3).lnk,$(subst $(SP),+$(NL),$(strip $(call fixpath,$2))))
$(file >>$(basename $3).lnk,$(call fixpath,$3))
$(file >>$(basename $3).lnk,$(call fixpath,$(basename $3).map))
$(file >>$(basename $3).lnk,$(call fixpath,$4);)
$(MSLINK) $1 @$(call fixpath,$(basename $3).lnk)
  endef
  # lib response file: one +module per line, & continues
  define make_lib
$(file >$(basename $1).rsp,$(subst $(SP), &$(NL),$(addprefix +,$(call fixpath,$2)));)
lib /nologo $(call fixpath,$1) @$(call fixpath,$(basename $1).rsp)
  endef
  # build-host helpers: large model (exeflat holds the whole kernel)
  define compile_host
$(call run_rsp,cl,$(basename $2).rsp,-nologo -AL -Os -I$(HDR) -Fo$(call fixpath,$(basename $2).obj) -Fe$(call fixpath,$2) $(call fixpath,$1))
  endef
  # mscl8.mak INITPATCH: INIT data out of DGROUP
  init_patch     = $(call fixpath,$(UTILS_PATCHOBJ)) _DATA=IDATA DATA=ID BSS=ID DGROUP=I_GROUP CONST=IC $(call fixpath,$1)

  MATH_CLIB := $(MSC_BASE)/lib/slibce.lib
  MATH_MODS := aflmul aFlshl aFNaulsh aFNauldi aFulrem aFulshr aFuldiv aFlrem aFldiv
  # (the ; in a response file: DJGPP make, without sh, splits commands at ;)
  math_extract = $(file >$(OBJ_LIB)/extract.rsp,$(addprefix *,$(MATH_MODS));)lib /nologo $(call fixpath,$(MATH_CLIB)) @$(call fixpath,$(OBJ_LIB)/extract.rsp)

  WC_KLIBS = $(OBJ_DRIVERS)/device.lib $(LIB_LIBM) $(KERNEL_SUBLIBS)
  define LINK_KERNEL_RECIPE
	$(call mslink,/ONERROR:NOEXE /ma /nologo,$(KERNEL_OBJS),$(OBJ_KERNEL)/kernel.exe,$(WC_KLIBS))
  endef
endif

# =====================================================================
# NASM + UPX
# =====================================================================
NASM := $(XNASM)
NASM_BASEFLAGS := -i $(HDR)/ -DXCPU=$(XCPU) $(NASMFLAGS)

# UPX kernel compression (enable by setting XUPX in config.mak, e.g.
# XUPX=upx --8086 --best).  Leave XUPX blank to disable.
ifneq ($(strip $(XUPX)),)
  UPXOPT := -U
else
  UPXOPT :=
endif

# Final kernel filename, e.g. kwc8632  (watcom / 8086 / FAT32).
KTARGET := $(KPREFIX)$(XCPU)$(XFAT)

# =====================================================================
# Generic pattern-rule machinery
# =====================================================================
# Order-only prerequisite directories (created on demand).
ALL_DIRS := $(OBJ_UTILS) $(OBJ_LIB) $(OBJ_DRIVERS) $(OBJ_BOOT) $(OBJ_KERNEL) $(BIN)

$(sort $(ALL_DIRS)):
	$(MKDIR) $(call fixpath,$@)

# DOS mkdir makes one level: the build directory first
$(filter $(BUILD)/%,$(ALL_DIRS)): | $(BUILD)

# Windows and Linux automatically mkdir directories, but DJGPP needs explict rule
$(BUILDROOT):
	$(MKDIR) $(call fixpath,$(BUILDROOT))
	
$(BUILD): | $(BUILDROOT)
	$(MKDIR) $(call fixpath,$(BUILD))
	
#$(OBJ_UTILS): | $(BUILDROOT) $(BUILD)
#	$(MKDIR) $(call fixpath,$(OBJ_UTILS))


# $(call DEFINE_COMPILE_RULES,OBJDIR,SRCDIR,CFLAGS) -> C + ASM patterns.
# NASM is told to search SRCDIR so %include "segs.inc" resolves.
# Always generate a per-object .lst listing
define DEFINE_COMPILE_RULES
$(1)/%.obj : $(2)/%.c | $(1)
	$$(call compile_c,$$<,$$@,$(3))

$(1)/%.obj : $(2)/%.asm | $(1)
	$$(NASM) -f $$(OBJFMT) -D$$(NASM_DEFINE) -i $(2)/ $$(NASM_BASEFLAGS) \
	  -l$$(@:.obj=.lst) -o $$@ $$<
endef

# =====================================================================
# utils/  -  host-native build helper programs
# =====================================================================
UTILS_EXEFLAT  := $(OBJ_UTILS)/exeflat.exe
UTILS_PATCHOBJ := $(OBJ_UTILS)/patchobj.exe
UTILS_UPXENTRY := $(OBJ_UTILS)/upxentry.bin
UTILS_UPXDEVIC := $(OBJ_UTILS)/upxdevic.bin

UTILS_TARGETS := $(UTILS_EXEFLAT) $(UTILS_PATCHOBJ) \
	         $(UTILS_UPXENTRY) $(UTILS_UPXDEVIC)

.PHONY: utils
utils: $(UTILS_TARGETS)

$(UTILS_EXEFLAT): utils/exeflat.c hdr/exe.h | $(BUILDROOT) $(BUILD) $(OBJ_UTILS)
	$(call compile_host,utils/exeflat.c,$@)

$(UTILS_PATCHOBJ): utils/patchobj.c | $(BUILDROOT) $(BUILD) $(OBJ_UTILS)
	$(call compile_host,utils/patchobj.c,$@)

$(UTILS_UPXENTRY): utils/upxentry.asm | $(BUILDROOT) $(BUILD) $(OBJ_UTILS)
	$(NASM) -f bin -i utils/ $(NASM_BASEFLAGS) -o $@ $<

$(UTILS_UPXDEVIC): utils/upxdevic.asm | $(BUILDROOT) $(BUILD) $(OBJ_UTILS)
	$(NASM) -f bin -i utils/ $(NASM_BASEFLAGS) -o $@ $<

# =====================================================================
# lib/  -  libm.lib math library routines from c-lib
# =====================================================================
LIB_LIBM := $(OBJ_LIB)/libm.lib

.PHONY: libm
libm: $(LIB_LIBM) |  $(BUILDROOT) $(BUILD)

ifneq ($(MATH_MODS),)
  # Borland, Turbo C and Microsoft C call long multiply, divide and shift
  # helpers from their C library.  The librarian extracts them into the
  # current directory; they move to $(OBJ_LIB), patchobj renames their code
  # class CODE to LCODE (the kernel's low resident code, kernel/segs.inc)
  # and they become libm.lib.
  MATH_OBJS := $(addprefix $(OBJ_LIB)/,$(addsuffix .obj,$(MATH_MODS)))

$(LIB_LIBM): $(UTILS_PATCHOBJ) | $(OBJ_LIB)
	$(if $(wildcard $@),$(RM) $(call fixpath,$@))
	$(math_extract)
	$(foreach m,$(MATH_MODS),$(CP) $m.obj $(call fixpath,$(OBJ_LIB)/$m.obj)$(NL)$(RM) $m.obj$(NL))
	$(foreach o,$(MATH_OBJS),$(call fixpath,$(UTILS_PATCHOBJ)) CODE=LCODE $(call fixpath,$o)$(NL))
	$(call make_lib,$@,$(MATH_OBJS))
else
  # Other compilers don't need libm extraction
$(LIB_LIBM): | $(OBJ_LIB)
	@echo Math library not needed for $(COMPILER)
	$(TOUCH) $(call fixpath,$@)
endif


# =====================================================================
# drivers/  -  device.lib
# =====================================================================
DRIVER_NAMES := floppy rdpcclk wrpcclk wratclk
DRIVER_OBJS  := $(addprefix $(OBJ_DRIVERS)/,$(addsuffix .obj,$(DRIVER_NAMES)))
DRIVERS_LIB  := $(OBJ_DRIVERS)/device.lib

$(eval $(call DEFINE_COMPILE_RULES,$(OBJ_DRIVERS),drivers,))

.PHONY: drivers
drivers: $(DRIVERS_LIB) |  $(BUILDROOT) $(BUILD)

$(DRIVERS_LIB): $(DRIVER_OBJS) | $(OBJ_DRIVERS)
	$(if $(wildcard $@),$(RM) $(call fixpath,$@))
	$(call make_lib,$@,$(DRIVER_OBJS))

# =====================================================================
# sys/boot/  -  FAT boot sectors (flat .bin images) from the sys submodule
# =====================================================================
# sys/ is the FDOS/sys repository (git submodule): sys/boot/ has the boot
# sector sources, sys/sys/ the SYS sources, sys/hdr/ the headers they use.
SYSDIR  := sys
SYSBOOT := $(SYSDIR)/boot
SYSSRC  := $(SYSDIR)/sys

BOOT_BINS := $(addprefix $(OBJ_BOOT)/,\
  fat12com.bin fat16com.bin fat32chs.bin fat32lba.bin oemfat12.bin oemfat16.bin)

nasmboot = $(NASM) -f bin -i $(SYSBOOT)/ $(NASMBOOTFLAGS) $(NASM_BASEFLAGS)

.PHONY: boot
boot: $(BOOT_BINS)

$(OBJ_BOOT)/fat12com.bin: $(SYSBOOT)/boot.asm $(SYSBOOT)/magic.mac | $(OBJ_BOOT)
	$(nasmboot) -dISFAT12 -o $@ -l$(OBJ_BOOT)/fat12com.lst $(SYSBOOT)/boot.asm
$(OBJ_BOOT)/fat16com.bin: $(SYSBOOT)/boot.asm $(SYSBOOT)/magic.mac | $(OBJ_BOOT)
	$(nasmboot) -dISFAT16 -o $@ -l$(OBJ_BOOT)/fat16com.lst $(SYSBOOT)/boot.asm
$(OBJ_BOOT)/fat32chs.bin: $(SYSBOOT)/boot32.asm $(SYSBOOT)/magic.mac | $(OBJ_BOOT)
	$(nasmboot) -o $@ -l$(OBJ_BOOT)/fat32chs.lst $(SYSBOOT)/boot32.asm
$(OBJ_BOOT)/fat32lba.bin: $(SYSBOOT)/boot32lb.asm $(SYSBOOT)/magic.mac | $(OBJ_BOOT)
	$(nasmboot) -o $@ -l$(OBJ_BOOT)/fat32lba.lst $(SYSBOOT)/boot32lb.asm
$(OBJ_BOOT)/oemfat12.bin: $(SYSBOOT)/oemboot.asm $(SYSBOOT)/magic.mac | $(OBJ_BOOT)
	$(nasmboot) -dISFAT12 -o $@ -l$(OBJ_BOOT)/oemfat12.lst $(SYSBOOT)/oemboot.asm
$(OBJ_BOOT)/oemfat16.bin: $(SYSBOOT)/oemboot.asm $(SYSBOOT)/magic.mac | $(OBJ_BOOT)
	$(nasmboot) -dISFAT16 -o $@ -l$(OBJ_BOOT)/oemfat16.lst $(SYSBOOT)/oemboot.asm

# =====================================================================
# kernel/  -  the FreeDOS kernel itself
# =====================================================================
# Object list (defines link order: kernel, the low
# resident assembly, the HMA_TEXT objects, then the INIT objects)
KERNEL_MODS := \
  kernel \
  entry io console serial printer asmsupt execrh nlssupt procsupt \
  int2f dosidle nls_hc apisupt intr irqstack \
  memdisk cpu dsk sysclk blockio chario systime error break dosfns \
  fatdir fatfs fattab fcbfns inthndlr ioctl memmgr task newstuff nls \
  network prf misc strings syspack lfnapi \
  config initoem main inithma dyninit initdisk initclk iprf iasmsupt

KERNEL_OBJS := $(addprefix $(OBJ_KERNEL)/,$(addsuffix .obj,$(KERNEL_MODS)))

# ---- header dependency groups
HDR_FILES := $(addprefix hdr/,\
  portab.h device.h mcb.h pcb.h fat.h fcb.h tail.h dtime.h process.h \
  dcb.h sft.h cds.h exe.h fnode.h dirmatch.h file.h clock.h kbd.h \
  error.h version.h) kernel/dyndata.h
KHEADERS     := $(HDR_FILES) kernel/globals.h kernel/proto.h
KINITHEADERS := $(HDR_FILES) kernel/init-mod.h kernel/init-dat.h

# Normal (HMA_TEXT) compile pattern rules for kernel/*.c and kernel/*.asm.
$(eval $(call DEFINE_COMPILE_RULES,$(OBJ_KERNEL),kernel,$(KERNEL_CFLAGS)))

# C header dependencies (append prerequisites).
KERNEL_C_HMA := blockio break chario dosfns dsk error fatdir fatfs \
	        fattab fcbfns inthndlr ioctl memmgr misc lfnapi \
	        newstuff network nls sysclk syspack systime task
$(foreach m,$(KERNEL_C_HMA),$(eval $(OBJ_KERNEL)/$(m).obj: $(KHEADERS)))
$(OBJ_KERNEL)/prf.obj: hdr/portab.h

# ASM include dependencies.
KSEGS := kernel/segs.inc
KSTK  := hdr/stacks.inc
$(OBJ_KERNEL)/apisupt.obj:  $(KSEGS)
$(OBJ_KERNEL)/asmsupt.obj:  $(KSEGS)
$(OBJ_KERNEL)/console.obj:  $(KSEGS) kernel/io.inc
$(OBJ_KERNEL)/cpu.obj:      $(KSEGS)
$(OBJ_KERNEL)/dosidle.obj:  $(KSEGS)
$(OBJ_KERNEL)/entry.obj:    $(KSEGS) $(KSTK)
$(OBJ_KERNEL)/execrh.obj:   $(KSEGS)
$(OBJ_KERNEL)/int2f.obj:    $(KSEGS) $(KSTK)
$(OBJ_KERNEL)/intr.obj:     $(KSEGS)
$(OBJ_KERNEL)/io.obj:       $(KSEGS) $(KSTK)
$(OBJ_KERNEL)/irqstack.obj: $(KSEGS)
$(OBJ_KERNEL)/kernel.obj:   $(KSEGS) kernel/ludivmul.inc
$(OBJ_KERNEL)/memdisk.obj:  $(KSEGS)
$(OBJ_KERNEL)/nls_hc.obj:   $(KSEGS)
$(OBJ_KERNEL)/nlssupt.obj:  $(KSEGS) $(KSTK)
$(OBJ_KERNEL)/printer.obj:  $(KSEGS) kernel/io.inc
$(OBJ_KERNEL)/procsupt.obj: $(KSEGS) $(KSTK)
$(OBJ_KERNEL)/serial.obj:   $(KSEGS) kernel/io.inc

# ---- INIT_TEXT-segment objects: different C flags + an object patch ---
# (Microsoft C's init_patch runs patchobj)
INIT_PATCH_DEP := $(if $(filter msc,$(COMPILER)),$(UTILS_PATCHOBJ))
define DEFINE_INIT_OBJ
$(OBJ_KERNEL)/$(1).obj: kernel/$(1).c $$(KINITHEADERS) $$(INIT_PATCH_DEP) | $$(OBJ_KERNEL)
	$$(call compile_c,$$<,$$@,$$(KERNEL_INITCFLAGS))
	$$(call init_patch,$$@)
endef
$(foreach m,config initoem main inithma dyninit initdisk initclk,\
  $(eval $(call DEFINE_INIT_OBJ,$(m))))

# iprf.obj: INIT-segment printf; its source #includes prf.c.
$(OBJ_KERNEL)/iprf.obj: kernel/iprf.c kernel/prf.c hdr/portab.h $(INIT_PATCH_DEP) | $(OBJ_KERNEL)
	$(call compile_c,$<,$@,$(KERNEL_INITCFLAGS))
	$(call init_patch,$@)

# iasmsupt.obj: the INIT-segment copy of asmsupt.asm (built with -D_INIT).
$(OBJ_KERNEL)/iasmsupt.obj: kernel/asmsupt.asm $(KSEGS) | $(OBJ_KERNEL)
	$(NASM) -f $(OBJFMT) -D$(NASM_DEFINE) -D_INIT -i kernel/ \
	  $(NASM_BASEFLAGS) -o $@ $<

# ---------------------------------------------------------------------
# REUSABLE TEMPLATE: build a static library from a kernel source subdir.
# ---------------------------------------------------------------------
# Allow the kernel to be factored into topical subdirectories (e.g.
# kernel/filesys/*.c for FAT logic, kernel/dosfns/*.c for the DOS API).
# For each such subdir this template:
#   * compiles every .c / .asm in it (HMA_TEXT flags, same header deps),
#   * archives the objects into $(OBJ_KERNEL)/<name>.lib,
#   * appends that lib to $(KERNEL_SUBLIBS) so it is linked into kernel.exe.
# It is driven by KERNEL_LIB_DIRS and is a harmless no-op until the
# directories actually exist (guarded by $(wildcard)), so you can add a
# new library simply by creating kernel/<name>/ and dropping sources in.
#
#   $(call KERNEL_SUBLIB,<subdir-name>)
# ---------------------------------------------------------------------
KERNEL_SUBLIBS :=
KERNEL_LIB_DIRS ?= filesys dosfns

define KERNEL_SUBLIB
$(1)_SRCDIR := kernel/$(1)
$(1)_OBJDIR := $$(OBJ_KERNEL)/$(1)
$(1)_CSRC   := $$(wildcard kernel/$(1)/*.c)
$(1)_ASRC   := $$(wildcard kernel/$(1)/*.asm)
$(1)_OBJS   := $$(patsubst kernel/$(1)/%.c,$$($(1)_OBJDIR)/%.obj,$$($(1)_CSRC)) \
	       $$(patsubst kernel/$(1)/%.asm,$$($(1)_OBJDIR)/%.obj,$$($(1)_ASRC))
$(1)_LIB    := $$(OBJ_KERNEL)/$(1).lib

$$($(1)_OBJDIR):
	$$(MKDIR) $$(call fixpath,$$@)

$$($(1)_OBJDIR)/%.obj : kernel/$(1)/%.c $$(KHEADERS) | $$($(1)_OBJDIR)
	$$(call compile_c,$$<,$$@,$$(KERNEL_CFLAGS))

$$($(1)_OBJDIR)/%.obj : kernel/$(1)/%.asm | $$($(1)_OBJDIR)
	$$(NASM) -f $$(OBJFMT) -D$$(NASM_DEFINE) -i kernel/$(1)/ -i kernel/ \
	  $$(NASM_BASEFLAGS) -o $$@ $$<

$$($(1)_LIB): $$($(1)_OBJS) | $$(OBJ_KERNEL)
	$$(if $$(wildcard $$@),$$(RM) $$(call fixpath,$$@))
	$$(call make_lib,$$@,$$($(1)_OBJS))

KERNEL_SUBLIBS += $$($(1)_LIB)
endef

# Instantiate the template for every configured subdir that exists.
$(foreach d,$(KERNEL_LIB_DIRS),\
  $(if $(strip $(wildcard kernel/$(d)/*.c) $(wildcard kernel/$(d)/*.asm)),\
    $(eval $(call KERNEL_SUBLIB,$(d)))))

# ---- link kernel.exe, flatten to kernel.sys, publish into bin/ --------
KERNEL_LINK_DEPS := $(DRIVERS_LIB) $(LIB_LIBM) $(KERNEL_SUBLIBS)

$(OBJ_KERNEL)/kernel.exe: $(KERNEL_OBJS) $(KERNEL_LINK_DEPS) | $(OBJ_KERNEL)
	$(LINK_KERNEL_RECIPE)

# exeflat command file (contents vary with UPX config -> regenerated).
$(OBJ_KERNEL)/exeflat.rsp: | $(OBJ_KERNEL)
	$(file >$@,-S0x10)
	$(file >>$@,-S0x78)
	$(file >>$@,-S0x79)
	$(file >>$@,-E$(UTILS_UPXENTRY))
	$(file >>$@,-D$(UTILS_UPXDEVIC))
	$(file >>$@,$(UPXOPT))
	$(file >>$@,$(XUPX))

$(OBJ_KERNEL)/kernel.sys: $(OBJ_KERNEL)/kernel.exe $(UTILS_EXEFLAT) \
	$(UTILS_UPXENTRY) $(UTILS_UPXDEVIC) $(OBJ_KERNEL)/exeflat.rsp
	$(call fixpath,$(UTILS_EXEFLAT)) $(OBJ_KERNEL)/kernel.exe $@ $(LOADSEG) @$(OBJ_KERNEL)/exeflat.rsp

KERNEL_OUT := $(BIN)/$(KTARGET).sys

$(KERNEL_OUT): $(OBJ_KERNEL)/kernel.sys | $(BIN)  $(BUILDROOT) $(BUILD)
	$(CP) $(call fixpath,$<) $(call fixpath,$@)
	$(CP) $(call fixpath,$<) $(call fixpath,$(BIN)/kernel.sys)
	$(CP) $(call fixpath,$(OBJ_KERNEL)/kernel.map) $(call fixpath,$(BIN)/$(KTARGET).map)

.PHONY: kernel
kernel: utils $(KERNEL_OUT)

# =====================================================================
# sys/  -  the kernel's minimal SYS.COM, from the sys submodule
# =====================================================================
# As the sys repository's own build.bld with MINIMAL=1: sys/sys/ is copied
# to $(OBJ_SYS)/src with config.$(SYS_CONFIG) as config.h (sys.h includes
# "config.h", which the compilers look for next to sys.h first), and
# sys.com is a tiny-model .COM of those sources.  bin2c (a build-host
# program) turns each boot sector into a C header (fat12com.bin ->
# fat12com.h, array fat12com) that putboot.c includes.
# SYS_CONFIG=fd (default) is FAT32 and SYS CONFIG; OEM=1 adds the
# OEM-compatible boot sectors (/OEM:PC, MS, W9x, RX, ...).
SYS_CONFIG ?= fd
OBJ_SYS   := $(BUILD)/sys
SYS_STAGE := $(OBJ_SYS)/src
SYS_BIN2C := $(OBJ_SYS)/bin2c.exe
SYS_HDRS  := $(patsubst $(OBJ_BOOT)/%.bin,$(OBJ_SYS)/%.h,$(BOOT_BINS))
SYS_NAMES := sys usage initopts cfgfiles putboot copy diskio_d prf getenv \
	     talloc fdkrncfg
SYS_OBJS  := $(addprefix $(OBJ_SYS)/,$(addsuffix .obj,$(SYS_NAMES)))
SYS_STAGED_H := $(addprefix $(SYS_STAGE)/,config.h sys.h diskio.h)
SYS_DEPS  := $(SYS_STAGED_H) $(SYS_HDRS) $(wildcard $(SYSDIR)/hdr/*.h)
# keep the staged copies and generated headers (make would delete them
# as intermediate files)
.SECONDARY: $(addprefix $(SYS_STAGE)/,$(addsuffix .c,$(SYS_NAMES))) \
	    $(SYS_STAGED_H) $(SYS_HDRS)
# (fixpath: older DOS Watcom wcc takes the / in -Ibuild/... for an option)
SYS_CFLAGS := -I$(call fixpath,$(OBJ_SYS)) -I$(call fixpath,$(SYSDIR)/hdr)
ifeq ($(OEM),1)
  SYS_CFLAGS += -DWITHOEMCOMPATBS
endif
ifeq ($(COMPILER),borland)
  # no floating point, no standard stack frame
  SYS_CFLAGS += -f- -k- -ff- -DFORSYS
endif
ifneq ($(filter turbo tc2,$(COMPILER)),)
  SYS_CFLAGS += -DFORSYS
endif

$(OBJ_SYS): | $(BUILD)
	$(MKDIR) $(call fixpath,$@)
$(SYS_STAGE): | $(OBJ_SYS)
	$(MKDIR) $(call fixpath,$@)

$(SYS_STAGE)/config.h: $(SYSSRC)/config.$(SYS_CONFIG) | $(SYS_STAGE)
	$(CP) $(call fixpath,$<) $(call fixpath,$@)
$(SYS_STAGE)/%.h: $(SYSSRC)/%.h | $(SYS_STAGE)
	$(CP) $(call fixpath,$<) $(call fixpath,$@)
$(SYS_STAGE)/%.c: $(SYSSRC)/%.c | $(SYS_STAGE)
	$(CP) $(call fixpath,$<) $(call fixpath,$@)

$(SYS_BIN2C): $(SYSSRC)/bin2c.c | $(OBJ_SYS)
	$(call compile_host,$(SYSSRC)/bin2c.c,$@)

$(OBJ_SYS)/%.h: $(OBJ_BOOT)/%.bin $(SYS_BIN2C) | $(OBJ_SYS)
	$(call fixpath,$(SYS_BIN2C)) $(call fixpath,$<) $(call fixpath,$@) $*

$(OBJ_SYS)/%.obj: $(SYS_STAGE)/%.c $(SYS_DEPS) | $(OBJ_SYS)
	$(call compile_c_tiny,$<,$@,$(SYS_CFLAGS))

$(OBJ_SYS)/sys.com: $(SYS_OBJS)
	$(call link_com,$(SYS_OBJS),$@)

# bin/sys.com, UPX-compressed when XUPX is set
$(BIN)/sys.com: $(OBJ_SYS)/sys.com | $(BIN)
	$(CP) $(call fixpath,$<) $(call fixpath,$@)
	$(if $(strip $(XUPX)),$(XUPX) -q $(call fixpath,$@))

.PHONY: sys
sys: $(BIN)/sys.com

# =====================================================================
# setver/  -  SETVER.SYS and CALLVER.COM (NASM flat binaries)
# =====================================================================
OBJ_SETVER := $(BUILD)/setver
SETVER_NASMFLAGS := -i $(HDR)/ -DXCPU=$(XCPU)

$(OBJ_SETVER): | $(BUILD)
	$(MKDIR) $(call fixpath,$@)

$(OBJ_SETVER)/setver.sys: setver/setver.asm | $(OBJ_SETVER)
	$(NASM) -f bin $(SETVER_NASMFLAGS) -l$(OBJ_SETVER)/setver.lst -o $@ $<

# callver.com: stock `nasm -o callver.com callver.asm`
$(OBJ_SETVER)/callver.com: setver/callver.asm | $(OBJ_SETVER)
	$(NASM) -f bin -l$(OBJ_SETVER)/callver.lst -o $@ $<

$(BIN)/setver.sys: $(OBJ_SETVER)/setver.sys | $(BIN)
	$(CP) $(call fixpath,$<) $(call fixpath,$@)
$(BIN)/callver.com: $(OBJ_SETVER)/callver.com | $(BIN)
	$(CP) $(call fixpath,$<) $(call fixpath,$@)

.PHONY: setver callver
setver: $(BIN)/setver.sys
callver: $(BIN)/callver.com

# =====================================================================
# Submodules (country, share)
# =====================================================================
# Each is a git submodule with its own makefile/build script.  We invoke
# it and hand down EVERY relevant variable so a submodule builds the same
# way whether driven from here or standalone (cd <dir> && make ...).
SUBVARS := COMPILER="$(COMPILER)" XCPU="$(XCPU)" XFAT="$(XFAT)" \
	   XNASM="$(XNASM)" XUPX="$(XUPX)" LOADSEG="$(LOADSEG)" \
	   ALLCFLAGS="$(ALLCFLAGS)" NASMFLAGS="$(NASMFLAGS)" \
	   WATCOM="$(WATCOM)" GCC_BASE="$(GCC_BASE)" BC_BASE="$(BC_BASE)" \
	   TC_BASE="$(TC_BASE)" MSC_BASE="$(MSC_BASE)" USE_TURBO="$(USE_TURBO)" \
	   PLATFORM="$(PLATFORM)" \
	   RM="$(RM)" RMDIR="$(RMDIR)" CP="$(CP)" MKDIR="$(MKDIR)" \
	   NASM="$(NASM)" OBJFMT="$(OBJFMT)" NASM_DEFINE="$(NASM_DEFINE)" \
	   TARGETOPT="$(TARGETOPT)" KPREFIX="$(KPREFIX)" \
	   KERNEL_CFLAGS="$(KERNEL_CFLAGS)" GEN_CFLAGS="$(GEN_CFLAGS)" \
	   TINY="$(TINY)" \
	   TOPDIR="$(CURDIR)" BOOTDIR="$(CURDIR)/$(OBJ_BOOT)" \
	   KERNELDIR="$(CURDIR)/kernel" BINDIR="$(CURDIR)/$(BIN)"
# (the sub-makefiles do not choose cmd.exe themselves: see SHELL above)
ifeq ($(PLATFORM),windows)
  SUBVARS += SHELL=cmd.exe
endif
export SEP
export DIRSEP := $(SEP)

.PHONY: country
country: | $(BIN)
ifneq ($(wildcard country/makefile country/Makefile),)
	@echo building the country submodule
	$(MAKE) -C country $(SUBVARS) production BINDIR="$(CURDIR)/$(BIN)"
else
	@echo country submodule not initialised - run: git submodule update --init
endif
	  
.PHONY: share
share: | $(BIN)
	$(if $(wildcard share/build.sh),\
	  @echo "==> building share submodule" && \
	  ( cd share && env COMPILER=$(COMPILER) ./build.sh ),\
	  @echo "share submodule not initialised - run: git submodule update --init")

# =====================================================================
# main entry and cleanup targets
# =====================================================================
.DEFAULT_GOAL := all

# Turbo C 2.01 cannot compile the sys sources (they overflow its macro
# table), so its all leaves sys out
ifeq ($(COMPILER),tc2)
  ALL_SYS :=
else
  ALL_SYS := sys
endif

.PHONY: all
# ($(info), not echo: the same output from sh, cmd and COMMAND.COM)
all: kernel $(ALL_SYS) setver callver country
	$(info --------------------------------------------------------------)
	$(info Build complete: COMPILER=$(COMPILER) XCPU=$(XCPU) XFAT=$(XFAT))
	$(info $(SP) kernel  -> $(BIN)/$(KTARGET).sys (+ $(BIN)/kernel.sys))
	$(if $(ALL_SYS),$(info $(SP) sys     -> $(BIN)/sys.com))
	$(info $(SP) setver  -> $(BIN)/setver.sys)
	$(info $(SP) callver -> $(BIN)/callver.com)

# clean: remove intermediates but KEEP final binaries and every *.map/*.lst.
CLEAN_FILES := $(wildcard \
  $(BUILD)/*/*.obj $(BUILD)/*/*.exe $(BUILD)/*/*.com $(BUILD)/*/*.bin \
  $(BUILD)/*/*.lib $(BUILD)/*/*.h   $(BUILD)/*/*.rsp $(BUILD)/*/*.lnk \
  $(BUILD)/*/*.err $(BUILD)/*/*.bak $(BUILD)/*/*.sys \
  $(BUILD)/kernel/*/*.obj $(SYS_STAGE)/*.c $(SYS_STAGE)/*.h TURBOC.CFG)

.PHONY: clean
clean:
	$(if $(wildcard country/makefile country/Makefile),-$(MAKE) -C country $(SUBVARS) clean)
	$(if $(strip $(CLEAN_FILES)),$(call rm_files,$(CLEAN_FILES)),$(info clean: no intermediates))
	$(info clean: kept *.map, *.lst and final binaries in $(BIN)/)

# clobber: remove ALL generated files - the whole build tree + bin/ binaries.
CLOBBER_FILES := $(sort $(wildcard \
  $(BIN)/kernel.sys $(BIN)/k*.sys $(BIN)/*.map \
  $(BIN)/sys.com $(BIN)/setver.sys $(BIN)/callver.com $(BIN)/country.sys \
  $(BIN)/share.com))

ifeq ($(PLATFORM),dos)
  # no rmdir /s, and DJGPP's wildcard cannot tell a directory from a file
  # ("dir/*/" and "dir/." match files too): every entry, deepest first, is
  # deleted when it is a file (DOS: "dir\nul" exists only for a directory),
  # else removed as a directory, its own entries being gone by then
  CLOBBER_TREE  := $(wildcard $(BUILDROOT)/*/*/*/* $(BUILDROOT)/*/*/* \
		   $(BUILDROOT)/*/* $(BUILDROOT)/*) $(wildcard $(BUILDROOT))
  rm_tree = $(foreach p,$(call fixpath,$(CLOBBER_TREE)),-if not exist $p\nul $(RM) $p$(NL)-if exist $p\nul rmdir $p$(NL))
else
  rm_tree = $(if $(wildcard $(BUILDROOT)),-$(RMDIR) $(call fixpath,$(BUILDROOT)))
endif

.PHONY: clobber
clobber:
	$(if $(wildcard country/makefile country/Makefile),-$(MAKE) -C country $(SUBVARS) clobber)
	$(rm_tree)
	$(if $(strip $(CLOBBER_FILES)),$(call rm_files,$(CLOBBER_FILES)),$(info clobber: no bin/ binaries))
	$(info clobber: removed build tree and generated binaries)

# =====================================================================
# Help / usage
# =====================================================================
.PHONY: help
help:
	@echo "FreeDOS kernel - unified GNU Make build system (needs Make 4.0+)"
	@echo ""
	@echo "Targets:"
	@echo "  all        build kernel + sys + setver + callver + country (default)"
	@echo "  kernel     build only $(BIN)/$(KTARGET).sys"
	@echo "  sys        build $(BIN)/sys.com (the kernel's minimal SYS; OEM=1 adds OEM boot sectors)"
	@echo "  setver     build $(BIN)/setver.sys"
	@echo "  callver    build $(BIN)/callver.com"
	@echo "  country    build the country submodule"
	@echo "  share      build the share submodule"
	@echo "  utils drivers boot lib   build individual components"
	@echo "  clean      remove intermediates, keep binaries + *.map/*.lst"
	@echo "  clobber    remove ALL generated files"
	@echo ""
	@echo "Configuration (set in config.mak or override on the command line):"
	@echo "  COMPILER = $(COMPILER)   (watcom|gcc|borland|msc; turbo/msvc/gcc-ia16 aliases)"
	@echo "  XCPU     = $(XCPU)       (86|186|286|386)"
	@echo "  XFAT     = $(XFAT)       (16|32)"
	@echo "  PLATFORM = $(PLATFORM)   (auto-detected: windows|dos|linux)"
	@echo "  BUILD    = $(BUILD)"
	@echo ""
	@echo "Common options (e.g. make debug=1 com=1 DEFINES=-DDEBUG_FINDFIRST):"
	@echo "  debug=1     -DDEBUG            printf=1  -DDEBUG_NEED_PRINTF"
	@echo "  lfnapi=1    -DWITHLFNAPI       win=1     -DWIN31SUPPORT"
	@echo "  com=1       COM-port debug     comport=N specific port (0/1/2)"
	@echo "  list=1      per-object .lst    DEFINES=  extra -D flags"
	@echo "  XUPX=...    UPX-compress the kernel (blank = disabled)"
