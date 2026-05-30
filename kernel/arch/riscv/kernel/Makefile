C_SRC := $(wildcard *.c)
ASM_SRC := $(wildcard *.S)
OBJ := $(C_SRC:.c=.o) $(ASM_SRC:.S=.o)
DEPS := $(C_SRC:.c=.d) $(ASM_SRC:.S=.d)
USER_MAIN_STAMP := .user_main

.PHONY: all clean FORCE

all: $(OBJ)

proc.o: $(USER_MAIN_STAMP)

$(USER_MAIN_STAMP): FORCE
	@if [ "$$(cat $@ 2>/dev/null)" != "$(T)" ]; then \
		echo "$(T)" > $@; \
	fi

clean:
	rm -f *.o *.d $(USER_MAIN_STAMP)

%.o: %.c
	$(GCC) $(CPPFLAGS) $(CFLAGS) $(LDFLAGS) -c $<

%.o: %.S
	$(GCC) $(CPPFLAGS) $(CFLAGS) $(LDFLAGS) -c $<

-include $(DEPS)
