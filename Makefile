.PHONY: pytest

PYTHON ?= python3.12
PYTEST_VENVS ?= $(patsubst %/,%,$(or $(TMPDIR),/tmp))/qie-pytest-venvs

# Run the Python tests the way CI does (Python 3.12, requirements-test.txt only)
# from a venv outside the worktree, built once per requirements-test.txt hash.
pytest:
	@venv="$(PYTEST_VENVS)/$$(shasum -a 256 requirements-test.txt | cut -c1-16)"; \
	if [ ! -f "$$venv/.installed" ]; then \
		rm -rf "$$venv" && \
		$(PYTHON) -m venv "$$venv" && \
		"$$venv/bin/python" -m pip install -q -r requirements-test.txt && \
		touch "$$venv/.installed" || exit 1; \
	fi; \
	"$$venv/bin/python" -m pytest -q
