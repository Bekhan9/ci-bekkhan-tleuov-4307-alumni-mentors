#!/bin/bash
set -eu
cd "$(git rev-parse --show-toplevel)"
python3 -m venv .venv-cloud
.venv-cloud/bin/python -m pip install -q -r requirements-dev.txt
.venv-cloud/bin/ruff check app tests
.venv-cloud/bin/ruff format --check app tests
.venv-cloud/bin/python -m pytest -q
