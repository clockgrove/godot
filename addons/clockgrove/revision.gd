## Projection revisions: canonical unsigned decimal strings with no upper bound. Godot has no big
## integer type and a revision may exceed 2^63, so they are compared and offset as strings.
extends RefCounted

static var _pattern := RegEx.create_from_string("^(0|[1-9][0-9]*)$")


static func is_revision(value: Variant) -> bool:
	return value is String and _pattern.search(value) != null


## -1, 0 or 1 as `a` is below, equal to or above `b`. Both are canonical, so length orders first.
static func compare(a: String, b: String) -> int:
	if a.length() != b.length():
		return -1 if a.length() < b.length() else 1
	if a == b:
		return 0
	return -1 if a < b else 1


## The larger of two revisions; "" stands for none.
static func later(a: String, b: String) -> String:
	if a.is_empty():
		return b
	if b.is_empty():
		return a
	return a if compare(a, b) >= 0 else b


## Whether `b` is more than `limit` revisions after `a`.
static func gap_exceeds(a: String, b: String, limit: int) -> bool:
	return compare(b, _plus(a, limit)) > 0


static func _plus(a: String, n: int) -> String:
	var digits := a.to_ascii_buffer()
	var carry := n
	var i := digits.size() - 1
	while carry > 0 and i >= 0:
		var sum := digits[i] - 48 + carry
		digits[i] = 48 + sum % 10
		carry = sum / 10
		i -= 1
	var result := digits.get_string_from_ascii()
	return (str(carry) + result) if carry > 0 else result
