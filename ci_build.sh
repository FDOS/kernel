#!/bin/sh

set -e

if [ -z "${BUILD_DIR}" ] ; then
  BUILD_DIR=$(pwd)
fi
echo BUILD_DIR is \"${BUILD_DIR}\"

# Output directory
rm -rf _output
mkdir _output

# GCC
mkdir _output/gcc
git clean -x -d -f -e test -e _output -e _downloads -e _watcom
make -C country clean
rm -rf sys/build
make all COMPILER=gcc
mv -n bin/kgc*.map bin/kgc*.sys _output/gcc/.
mv -n bin/sys.com bin/setver.sys bin/callver.com bin/country.sys _output/gcc/.
# GCC share
(
  cd share
  git submodule update --init --recursive
  git clean -x -d -f
  env COMPILER=gcc ./build.sh
)
mv -n share/src/share.com _output/gcc/.
mv -n share/src/share.map _output/gcc/.

# Open Watcom Environment Setup
export WATCOM=$BUILD_DIR/_watcom
export PATH=$BUILD_DIR/bin:$PATH:$WATCOM/binl64

mkdir _output/wc
git clean -x -d -f -e test -e _output -e _downloads -e _watcom
make -C country clean
rm -rf sys/build
make all COMPILER=watcom
mv -n bin/kwc*.map bin/kwc*.sys _output/wc/.
mv -n bin/sys.com bin/setver.sys bin/callver.com bin/country.sys _output/wc/.

## DOS (GCC)
#mkdir _output/gcc_dos
#git clean -x -d -f -e test -e _output -e _downloads -e _watcom
#{
#  echo set COMPILER=GCC
#  echo set MAKE=make
#  echo set XCPU=386
#  echo set XFAT=32
#  echo set XNASM=nasm
#  echo set OLDPATH=%PATH%
#  echo set PATH='C:\\devel\\i16gnu\\bin;C:\\devel\\nasm;C:\\bin;%OLDPATH%'
#} | unix2dos > config.bat

#dosemu -td -q -K . -E "build.bat"

# DOS (Watcom): the GNU makefile run by DJGPP make (GNU make 4.4,
# C:\bin\make.exe from ci_prereq.sh) inside dosemu, with the DOS Open
# Watcom.  dosemu does not return make's status: the mv below fails when
# the kernel was not built.
mkdir _output/wc_dos
git clean -x -d -f -e test -e _output -e _downloads -e _watcom
make -C country clean
rm -rf sys/build
{
  echo set WATCOM='C:\\devel\\watcomc'
  echo set INCLUDE='%WATCOM%\\h'
  echo set DOS4G=QUIET
  echo set PATH='C:\\bin;%WATCOM%\\binw;C:\\devel\\nasm;%PATH%'
  echo 'make all COMPILER=watcom XCPU=386 XFAT=32 "XUPX=upx --8086 --best"'
} | unix2dos > dosbuild.bat

dosemu -td -q -K . -E "dosbuild.bat"
mv -n bin/kwc*.map bin/kwc*.sys _output/wc_dos/.
mv -n bin/sys.com bin/setver.sys bin/callver.com bin/country.sys _output/wc_dos/.

# DOS (Turbo C 2.01): the GNU makefile run by DJGPP make inside dosemu,
# as the Watcom DOS build above (TC_BASE: the makefile finds tcc.exe there)
if [ -d ${HOME}/.dosemu/drive_c/tc201 ] ; then
  mkdir _output/tc_dos
  git clean -x -d -f -e test -e _output -e _downloads -e _watcom
  make -C country clean
  rm -rf sys/build
  {
    echo set TC_BASE='C:\\tc201'
    echo set PATH='C:\\bin;C:\\devel\\nasm;%PATH%'
    echo 'make all COMPILER=tc2 XCPU=86 XFAT=32'
  } | unix2dos > dosbuild.bat

  dosemu -td -q -K . -E "dosbuild.bat"
  mv -n bin/ktc*.map bin/ktc*.sys _output/tc_dos/.
  mv -n bin/sys.com bin/setver.sys bin/callver.com bin/country.sys _output/tc_dos/.
  # TC share
  (
    cd share
    git submodule update --init --recursive
    git clean -x -d -f
    env COMPILER=tcc2-emu ./build.sh
  )
  mv -n share/src/share.com _output/tc_dos/.
  mv -n share/src/share.map _output/tc_dos/.
fi

echo done
