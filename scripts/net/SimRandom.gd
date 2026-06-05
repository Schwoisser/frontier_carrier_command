class_name SimRandom
extends RefCounted

# ── Deterministic randomness for lockstep (multiplayer Phase 0 seam) ─────────
#
# Lockstep requires every client to compute identical sim state from identical
# inputs. Any gameplay value derived from global randf()/randi() desyncs clients.
# This helper replaces those calls with a PURE FUNCTION of an integer key — the
# same key yields the same value on every client, every run.
#
# The key MUST be built only from already-synchronized state. Good key parts:
#   - the current sim tick (TacticalView._sim_tick)
#   - a unit id, hardpoint index, projectile id
#   - the match seed (NetManager.match_seed)
# NEVER fold in wall-clock time, frame delta, render-frame counters, _selected_id,
# camera, hover, or anything that varies per client — those are non-deterministic.
#
# Cosmetic-only randomness (explosion debris angle, starfield twinkle, tracer
# jitter) may keep a local RNG ONLY IF the value never feeds a sim read. When in
# doubt, route it through here.
#
# Determinism scope: identical results across clients running the SAME engine
# build (the lockstep target). Cross-platform / cross-build bit-identity is not
# guaranteed by integer hashing alone, but is irrelevant for same-build matches.

const _MANTISSA: int = 0x1FFFFFFFFFFFFF      # 53 bits
const _MANTISSA_DIV: float = 9007199254740992.0  # 2^53


# splitmix64-STYLE finalizer — strong avalanche, no state. NOTE: GDScript `>>` is
# arithmetic (sign-propagating), so this is NOT the canonical unsigned splitmix64
# sequence. It is still a pure, well-distributed, deterministic-per-build hash —
# which is all lockstep needs (all peers run the same engine build). Do not rely
# on it matching a reference splitmix64 implementation byte-for-byte.
static func hash64(x: int) -> int:
	x = x + -7046029254386353131   # 0x9E3779B97F4A7C15 as signed int64
	x = (x ^ (x >> 30)) * -4658895280553007687  # 0xBF58476D1CE4E5B9
	x = (x ^ (x >> 27)) * -7723592293110705685  # 0x94D049BB133111EB
	x = x ^ (x >> 31)
	return x


# Combine several key parts into one hash. Order matters (so (a,b) != (b,a)).
static func mix(parts: Array) -> int:
	var h: int = -3750763034362895579  # 0xCBF29CE484222325 FNV offset, signed
	for p: int in parts:
		h = hash64(h ^ p)
	return h


# Deterministic float in [0.0, 1.0) from an integer key.
static func randf_key(key: int) -> float:
	return float(hash64(key) & _MANTISSA) / _MANTISSA_DIV


# Deterministic float in [0.0, 1.0) from several key parts.
static func randf_mix(parts: Array) -> float:
	return float(mix(parts) & _MANTISSA) / _MANTISSA_DIV


# Deterministic float in [lo, hi).
static func randf_range_key(key: int, lo: float, hi: float) -> float:
	return lo + randf_key(key) * (hi - lo)


# Deterministic Bernoulli trial: true with probability p.
static func chance(key: int, p: float) -> bool:
	return randf_key(key) < p


# Deterministic int in [lo, hi] inclusive.
static func randi_range_key(key: int, lo: int, hi: int) -> int:
	if hi <= lo:
		return lo
	var span: int = hi - lo + 1
	return lo + absi(hash64(key) % span)
