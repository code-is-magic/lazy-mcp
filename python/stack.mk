# managed by template-core: the python stack's targets. The root Makefile includes every */stack.mk;
# this one feeds the composites (`make setup`, `lint`, `check`, `fix`, `test`, `audit`, `upgrade`).
# Stack-internal targets are `python-*`; lifecycle and CI verbs keep their plain names.
HOST_TARGETS += release-pr release-pr-dry-run

release-pr: ## host: open or update the one release PR from python/changelog.d/
release-pr-dry-run: ## host: preview the release PR from python/changelog.d/
release-pr release-pr-dry-run:
	@python3 tools/dev.py --with-args dk release pr --lock "uv lock --directory python" $(if $(filter release-pr-dry-run,$@),--dry-run)

ifeq ($(IN_DEVCONTAINER),1)
UV := uv --directory python
STACK_SETUP += python-setup
STACK_PREK += python/
STACK_LINT += python-lint
STACK_CHECK += python-check
STACK_FIX += python-fix
STACK_TEST += python-test
STACK_AUDIT += python-audit
STACK_UPGRADE += python-upgrade
STACK_CHECK_CORE += python-fragments

.PHONY: python-setup python-check python-lint python-types python-test python-fix python-audit
.PHONY: python-upgrade
.PHONY: python-add test-on test-live

# Compiled as they are installed: Python writes no bytecode in the devcontainer (the image's
# PYTHONDONTWRITEBYTECODE keeps it out of the checkout), so otherwise every run would compile the
# dependencies again. A flag here, not UV_COMPILE_BYTECODE: with that, each `uv run` checks every
# installed file (https://github.com/Richard-Lynch/template-core/issues/313).
python-setup: ## python: install dependencies (creates/refreshes python/uv.lock; CI's UV_LOCKED=1 fails a stale one)
	$(UV) sync --all-groups --compile-bytecode

python-check: python-lint python-types python-test python-docs-build api-check ## python: the stack's gate (CI's python job)

python-lint: ## python: its prek hooks (ruff, import rules, ...) over python/, ast-grep rule tests, deptry
	python3 make/prek_lint.py python/
	$(UV) run ast-grep test --skip-snapshot-tests
	$(UV) run deptry src

python-types: ## python: pyrefly
	$(UV) run pyrefly check

# With ARGS, coverage is measured but not held to the floor (FLOOR_OFF: make/core.mk).
PYTEST = pytest $(if $(FLOOR_OFF),--cov-fail-under=0) $(ARGS)
# Each run's coverage data goes in a new directory, removed at the end: a run stopped early (`-x`)
# leaves data files behind, and pytest-cov deletes those beside its own, a running run's too. Not with
# `--cov-append`, which adds to the last run's data. `|| true`: the tests' exit status stands.
OWN_COVERAGE = $(if $(findstring --cov-append,$(ARGS)),,data=$$(mktemp -d /tmp/coverage.XXXXXX); trap 'rm -rf "$$data" || true' EXIT; COVERAGE_FILE="$$data/.coverage")
python-test: ## python: pytest + coverage; with pytest's arguments, no coverage floor: ARGS="-k <name> -x"; one test 50 times: ARGS="<test id> --count=50"
	$(OWN_COVERAGE) $(UV) run $(PYTEST)
	$(FLOOR_NOTE)

test-live: ## python: only the live tests (real services, credentials from the environment): [ARGS=...]
	$(UV) run pytest -m live --no-cov $(ARGS) || test $$? -eq 5 # 5: no live tests (yet)

python-fix: ## python: format + autofix
	$(UV) run ruff format
	$(UV) run ruff check --fix

python-audit: ## python: known vulnerabilities in the locked dependencies
	$(UV) audit

python-upgrade: ## python: upgrade every dependency inside the cooldown
	$(UV) lock --upgrade

python-add: ## python: add dependencies inside the cooldown: ARGS="httpx2" or ARGS="--dev x"
	$(if $(ARGS),,$(error ARGS is required, e.g. make python-add ARGS=httpx2))
	$(UV) add $(ARGS)

test-on: ## python: tests on another interpreter in its own venv: PYTHON=3.13 [ARGS=...]
	$(if $(PYTHON),,$(error PYTHON is required, e.g. make test-on PYTHON=3.13))
	$(OWN_COVERAGE) UV_LINK_MODE=copy UV_PROJECT_ENVIRONMENT=/tmp/venv-$(PYTHON) $(UV) run --locked --all-groups --python $(PYTHON) $(PYTEST)
	$(FLOOR_NOTE)

.PHONY: build api-check fragment python-fragments
build: ## python: sdist + wheel into python/dist/
	$(UV) build

api-check: ## python: fail on a breaking public-API change since the last release tag (griffe)
	dk python api-check

fragment: ## python: add this PR's changelog fragment to python/changelog.d/ (its README lists the types): TYPE=fixed TEXT="Fix the parser." [ARGS="--slug name"]
	$(if $(value TYPE),,$(error TYPE is required, e.g. make fragment TYPE=fixed TEXT="Fix the parser."))
	$(if $(value TEXT),,$(error TEXT is required, e.g. make fragment TYPE=fixed TEXT="Fix the parser."))
	dk release fragment "$$FRAGMENT_TYPE" "$$FRAGMENT_TEXT" $(ARGS)
# Through the environment, verbatim, as `make module` passes its NAME and DESCRIPTION.
fragment: export FRAGMENT_TYPE := $(value TYPE)
fragment: export FRAGMENT_TEXT := $(value TEXT)

# The PR gate for changelog fragments (in `make check-core`, which CI runs with the full history):
# a shipped change needs a fragment (or the `no-changelog` label); the version and the CHANGELOG
# move only in the release PR. A repo never pushed has no origin/main to compare with.
# On a detached HEAD dk asks GitHub before it compares anything. Outside CI, a commit of origin/main
# with a clean tree has nothing to compare, so dk isn't run and no login is needed.
python-fragments: ## python: changelog fragments against origin/main (CI's core job; `make fragment` adds one)
	@if ! git rev-parse --quiet --verify origin/main > /dev/null; then \
		echo "python-fragments: no origin/main to compare with yet: not checked"; \
	elif [ -z "$${CI:-}" ] && git merge-base --is-ancestor HEAD origin/main && s=$$(git status --porcelain --untracked-files=all) && [ -z "$$s" ]; then \
		echo "python-fragments: ok, nothing here that isn't on origin/main"; \
	else dk release check-fragments; fi

.PHONY: python-docs python-docs-build docs-deploy
python-docs: ## python: docs with live reload on :8001; `make urls` for the address
	$(UV) run zensical serve --dev-addr 0.0.0.0:8001

python-docs-build: ## python: build the site into python/site/ (strict in zensical.toml: broken links fail)
	$(UV) run zensical build --clean

docs-deploy: ## python: commit VERSION (and move ALIAS) to the local gh-pages branch with mike; CI pushes it
	$(if $(VERSION),,$(error VERSION is required, e.g. make docs-deploy VERSION=dev))
	$(UV) run mike deploy --update-aliases $(VERSION) $(ALIAS)
endif
