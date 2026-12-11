# contrib/hashagg/Makefile

MODULE_big = hashagg
OBJS = \
	$(WIN32RES) \
	hashagg.o

EXTENSION = hashagg
DATA = hashagg--0.1.sql
PGFILEDESC = "hashagg - row and multiset hashes for comparing tables"

REGRESS = hashagg

ifdef USE_PGXS
PG_CONFIG = pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)
else
subdir = contrib/hashagg
top_builddir = ../..
include $(top_builddir)/src/Makefile.global
include $(top_srcdir)/contrib/contrib-global.mk
endif
