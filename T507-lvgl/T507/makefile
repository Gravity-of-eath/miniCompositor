BIN_DIR		=./bin
OBJ_DIR		=./objs
MODULE		=$(BIN_DIR)/liblvgl
CINCLUDE	= -I.
DEFINES     =-DHAVE_PTHREADS -DPLATFORM_LINUX -DUSE_SUNXIFB_DOUBLE_BUFFER


DIRS		=$(shell find . -type d)
SRCS		=$(foreach dir, $(DIRS), $(wildcard $(dir)/*.c))
SRCS		+=porting.c

LOCAL_CFLAGS=-std=c11 -Wno-unused-variable -Wno-unused-parameter -Wno-unused-function -Wno-implicit-function-declaration


SILENT_CPP  = @echo "CPP    $(rel_top_srcdir)$@";
SILENT_CC   = @echo "CC     $(rel_top_srcdir)$@";
SILENT_S    = @echo "S      $(rel_top_srcdir)$@";
SILENT_GCH  = @echo "GCH    $(rel_top_srcdir)$@";
SILENT_MM   = @echo "MM     $(rel_top_srcdir)$@";
SILENT_AR   = @echo "AR     $(rel_top_srcdir)$@";
SILENT_LD   = @echo "LD     $(rel_top_srcdir)$@";



OBJS		=$(filter %.o, $(SRCS:.c=.o) $(SRCS:.cpp=.o))

DEPS+=$(filter %.P,$(OBJS:.o=.P))

GEN_DEPS=\
  cp $*.d $*.P \
  && sed -e 's/\#.*//' -e 's/^[^:]*: *//' -e 's/ *\\$$//' \
         -e '/^$$/ d' -e 's/$$/ :/' < $*.d >> $*.P \
  && mv $*.P $*.o $(OBJ_DIR) \
  && rm -f $*.d \
  || ( rm -f $*.P $@ && exit 1 )

all:clean checkdir $(MODULE)
	@echo "compile all"

checkdir:
	test -d $(OBJ_DIR) || mkdir -p $(OBJ_DIR)
	test -d $(BIN_DIR) || mkdir -p $(BIN_DIR)

$(MODULE):$(OBJS)
	@echo "$(MODULE).a"; $(AR) rv $(MODULE).a $(OBJ_DIR)/*.o

%.o:%.c
	@rm -f $@
	$(SILENT_CC) $(CC) -MF $*.d -MD -c $(CFLAGS) $(LOCAL_CFLAGS) $(CINCLUDE) $(DEFINES) -c $^ -o $@ && $(GEN_DEPS)

clean:
	rm -rf $(BIN_DIR)
	rm -rf $(OBJ_DIR)
