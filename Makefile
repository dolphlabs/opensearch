SLANGC ?= slangc

.PHONY: test live
test:
	$(SLANGC) test src/opensearch

# The client against opensearchproject/opensearch in Docker (needs docker).
live:
	SLANGC="$(SLANGC)" sh ./tests/live/run.sh
