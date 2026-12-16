from importlib import import_module

sandbox_probe = import_module("sandbox_probe")

assert sandbox_probe.answer() == 42
print("NATIVE_PYTHON_WHEEL_PASS")
