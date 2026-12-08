# Stand-in for `objdump -T <file>`: prints the fixture text named in $GLIBC_FLOOR_FIXTURES
# for the file's basename (a file's content is its fixture name), as real objdump would print.
import os, sys
path = sys.argv[-1]
name = open(path).read().strip()
sys.stdout.write("%s:     file format elf64-x86-64\n\n" % path)
sys.stdout.write(open(os.path.join(os.environ["GLIBC_FLOOR_FIXTURES"], name)).read())
