#!/usr/bin/env bash
# run-android-rest-check.sh with its output in rest-run.out - one argument-free entry point for a detached launch
cd "$(dirname "$0")" || exit 3
exec bash run-android-rest-check.sh > rest-run.out 2>&1
