class_name TestBase
extends RefCounted

# Minimal test runner base — no dependencies, no autoloads needed.

var _pass := 0
var _fail := 0
var _name := "Test"


func _init(name: String) -> void:
	_name = name


func eq(label: String, got: Variant, expected: Variant) -> void:
	if got == expected:
		_pass += 1
	else:
		_fail += 1
		push_warning("[FAIL] %s :: %s  got=%s  expected=%s" % [_name, label, str(got), str(expected)])


func approx(label: String, got: float, expected: float, tol: float = 0.001) -> void:
	if absf(got - expected) <= tol:
		_pass += 1
	else:
		_fail += 1
		push_warning("[FAIL] %s :: %s  got=%.4f  expected=%.4f  tol=%.4f" % [_name, label, got, expected, tol])


func ok(label: String, cond: bool) -> void:
	if cond:
		_pass += 1
	else:
		_fail += 1
		push_warning("[FAIL] %s :: %s" % [_name, label])


func report() -> String:
	var total := _pass + _fail
	if _fail == 0:
		return "[PASS] %s — %d/%d" % [_name, _pass, total]
	return "[FAIL] %s — %d/%d passed, %d failed" % [_name, _pass, total, _fail]


func failed() -> bool:
	return _fail > 0
