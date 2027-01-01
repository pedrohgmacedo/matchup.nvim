UPSTREAM_REPO ?= https://github.com/andymass/vim-matchup.git
NVIM ?= nvim

.PHONY: test check sync-queries

test:
	$(NVIM) --headless --clean -u NONE --cmd "set rtp+=." -l tests/matchup_spec.lua

check:
	uv run scripts/check.py

sync-queries:
	uv run scripts/sync_queries.py "$(UPSTREAM_REPO)"
