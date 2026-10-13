#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
npm --prefix WebEditor ci
npm --prefix WebEditor run build
