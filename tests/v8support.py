"""Shared helpers for the V8 tests (loading hyphenated modules, locating assets)."""
import importlib.util
import sys
from pathlib import Path

ASSETS = Path(__file__).resolve().parents[1] / 'engine/assets'


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), ASSETS / (name + '.py'))
    mod = importlib.util.module_from_spec(spec)
    sys.modules[mod.__name__] = mod  # required by dataclasses
    spec.loader.exec_module(mod)
    return mod
