extends RefCounted

## Per-mission spawn layouts (intercept, sweep, defend, recon, battle,
## relieve, escort, logistic strike).
## Moved out of TacticalView.gd (pure structural refactor). All state stays
## on the view: this helper reads and writes it through `tv`.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


func _spawn_intercept(fleet: Dictionary) -> void:
	# Pure-frigate probe. Every frigate spawns at the right edge with ai_state
	# "probe" and a left-edge waypoint biased toward the friendly border sector
	# they're heading for. Probes only flip aggressive once a friendly enters
	# detect_range; reaching the waypoint counts as an escape (intel leaked).
	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = TV.SimRand.mix([tv._sector_seed(), 13])
	var frigates: int = maxi(int(fleet.get("frigates", 0)), 3)

	# Border sector — the friendly-controlled neighbour the probe is reporting
	# back to. Used both for biasing the waypoint y and (on escape) leaking
	# friendly losses into that sector's fleet.
	tv._intercept_border_sector = _resolve_intercept_border_sector()
	var waypoint_y: float = TV.WORLD_H * 0.5
	if tv._intercept_border_sector >= 0:
		var hq_idx: int = _find_hq_sector()
		var bsec: SectorData = WarStateManager.sectors[tv._intercept_border_sector]
		# Bias the probe's left-edge waypoint y toward the friendly border
		# sector relative to HQ. We don't have a world-space mapping for sector
		# positions, so map the sector's y vs HQ.y to a fraction of WORLD_H.
		if hq_idx >= 0:
			var hq: SectorData = WarStateManager.sectors[hq_idx]
			# Normalise around HQ.y so the probe heads above/below the map
			# centre based on the border sector's offset from HQ. Magnitude is
			# capped so the waypoint stays inside the playable arena.
			var dy: float = bsec.position.y - hq.position.y
			waypoint_y = clampf(TV.WORLD_H * 0.5 + dy, 200.0, TV.WORLD_H - 200.0)
	var waypoint := Vector2(200.0, waypoint_y)

	tv._intercept_initial = frigates
	tv._intercept_escaped = 0
	tv._intercept_outcome_tier = -1

	# Stagger probes into 2–3 loose waves at progressively deeper X (each wave
	# ~2500 px further back) and widen the Y spread into a front, so the player
	# can't clear the whole threat in one pass at the goal line — catching the
	# early wave forward means committing wings, not camping (Hybrid: lean into
	# the border-defence geometry that already fits the 8x map).
	var wave_count: int = 2 if frigates <= 4 else 3
	for i in frigates:
		var wave: int = i % wave_count
		var spread := (float(i) - float(frigates - 1) * 0.5) * 520.0
		var pos := Vector2(
			TV.WORLD_W - 570.0 - float(wave) * 2500.0 + rng.randf_range(-200, 0),
			waypoint_y + spread + rng.randf_range(-60, 60)
		)
		pos = pos.clamp(Vector2(TV.WORLD_W - 8000.0, 285.0),
				Vector2(TV.WORLD_W - 285.0, TV.WORLD_H - 285.0))
		var u := tv._spawner._new_enemy("frigate", pos, rng)
		# Probe AI: steer toward destination, ignore the player until detected.
		# is_aggressive stays false so a probe that loses sight after engaging
		# falls back to "patrol" rather than "advance" (it isn't a hunter).
		u.ai_state = "probe"
		u.is_aggressive = false
		u.destination = waypoint
		# Face the waypoint immediately so the probe doesn't waste its first
		# seconds turning around — frigates spawn already pointed home.
		u.facing = (waypoint - pos).angle()
		if tv._primary_id == -1:
			u.is_primary_target = true
			tv._primary_id = u.id

	if tv._primary_id == -1:
		var u := tv._spawner._new_enemy("frigate", Vector2(TV.WORLD_W - 300.0, waypoint_y), rng)
		u.ai_state = "probe"
		u.is_aggressive = false
		u.destination = waypoint
		u.facing = (waypoint - u.position).angle()
		u.is_primary_target = true
		tv._primary_id = u.id
		tv._intercept_initial = maxi(tv._intercept_initial, 1)


# Resolve the friendly-controlled border sector this probe is heading toward —
# the friendly neighbour of the target sector that lies closest to HQ. Returns
# -1 when no such neighbour exists (defensive — generator already required a
# friendly-adjacent target, but mission state can drift between scheduling and
# execution).
func _resolve_intercept_border_sector() -> int:
	if tv._mission == null:
		return -1
	var sectors: Array = WarStateManager.sectors
	var target_idx: int = tv._mission.target_sector_idx
	if target_idx < 0 or target_idx >= sectors.size():
		return -1
	var target: SectorData = sectors[target_idx]
	var hq_idx: int = _find_hq_sector()
	var hq_pos: Vector2 = sectors[hq_idx].position if hq_idx >= 0 else Vector2.ZERO
	var best: int = -1
	var best_dist: float = INF
	for nb_idx in target.adjacent_indices:
		var nb: SectorData = sectors[nb_idx]
		if nb.control != SectorData.SectorControl.FRIENDLY:
			continue
		var d: float = nb.position.distance_to(hq_pos) if hq_idx >= 0 else 0.0
		if d < best_dist:
			best_dist = d
			best = nb_idx
	return best


func _find_hq_sector() -> int:
	var sectors: Array = WarStateManager.sectors
	for i in sectors.size():
		if (sectors[i] as SectorData).is_hq:
			return i
	return -1


# Despawn a probe frigate that reached its escape waypoint. Counts toward the
# INTERCEPT escape penalty (war-state leak applied at _finish, mirroring the
# LOGISTIC_STRIKE production-debit pattern).
func _intercept_frigate_escape(unit: TV.TUnit) -> void:
	tv._effects._jump_in(unit.position)
	tv._intercept_escaped += 1
	# Hand the primary-target ring to another live probe, if any.
	if unit.is_primary_target:
		unit.is_primary_target = false
		for u: TV.TUnit in tv._units.values():
			if u.team == 1 and u.unit_type == "frigate" and u.hull > 0.0 \
					and u.id != unit.id and u.ai_state == "probe":
				u.is_primary_target = true
				tv._primary_id = u.id
				break
	tv._units.erase(unit.id)
	tv._notif("PROBE FRIGATE JUMPED OUT", 2.5)


# Spring the whole nebula nest at once: flip every ambusher sharing the
# triggering unit's nebula anchor to pursue the spotted target in the same
# frame, so the ambush reads as one beat rather than a staggered trickle.
func _wake_co_nebula_ambushers(trigger: TV.TUnit, target_id: int) -> void:
	var nc: Vector2 = trigger.patrol_center
	for u: TV.TUnit in tv._units.values():
		if u.team == trigger.team and u.ai_state == "ambush" \
				and u.patrol_center.distance_squared_to(nc) < 1.0:
			tv._spawner._make_aggressive(u)
			u.ai_state = "pursue"
			u.target_id = target_id


func _spawn_sweep(fleet: Dictionary) -> void:
	# Deterministic ambush roll seeded from the target sector — the same sector
	# always rolls the same ambush variant, so the player can recognise a
	# "this one likes to hide" picket if they re-attack it.
	var ambush_rng := RandomNumberGenerator.new()
	ambush_rng.seed = hash(tv._mission.target_sector_idx if tv._mission else 0)
	var ambush_nebula: Dictionary = {}
	if ambush_rng.randf() < 0.5:
		ambush_nebula = _pick_approach_nebula()

	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = TV.SimRand.mix([tv._sector_seed(), 14])
	# Pack pulled left onto the approach axis (Hybrid): was 0.65·W (~12.9k px from
	# the x≈1415 arrival), now 0.52·W so contact comes in a shorter cruise.
	var cx := TV.WORLD_W * 0.52
	var cy := TV.WORLD_H * 0.5
	var destroyers: int = maxi(int(fleet.get("destroyers", 0)), 2)
	var frigates: int = int(fleet.get("frigates", 0))
	for i in destroyers:
		var u: TV.TUnit
		if not ambush_nebula.is_empty():
			# Place the destroyer somewhere inside the nebula. Sample within the
			# blob silhouette; fall back to the centre if no inside sample lands
			# (shouldn't happen with the budget below, but keeps the spawn safe).
			var pos := _sample_inside_nebula(ambush_nebula, rng)
			u = tv._spawner._new_enemy("destroyer", pos, rng)
			# Override the standard "advance" assignment with ambush state and
			# re-anchor patrol_center to the nebula so the destroyer orbits its
			# hiding spot until acquired.
			u.ai_state = "ambush"
			u.is_aggressive = true
			var nc: Vector2 = ambush_nebula["center"]
			var nr: float   = ambush_nebula["radius"]
			u.patrol_center = nc
			# Orbit nearer the cloud edge (was 0.45/120/320) so the ambusher
			# acquires an approaching wing at a felt range on the 8x map instead
			# of only at knife distance.
			u.patrol_radius = clampf(nr * 0.55, 320.0, 700.0)
			u.patrol_angle = rng.randf() * TAU
		else:
			var spread := (float(i) - float(destroyers - 1) * 0.5) * 200.0
			var pos := Vector2(cx + rng.randf_range(-250, 250), cy + spread + rng.randf_range(-30, 30))
			pos = pos.clamp(Vector2(285, 285), Vector2(TV.WORLD_W - 285, TV.WORLD_H - 285))
			u = tv._spawner._new_enemy("destroyer", pos, rng)
			tv._spawner._make_aggressive(u)
		if tv._primary_id == -1:
			u.is_primary_target = true
			tv._primary_id = u.id
	# Frigate outriders stay outside the nebula — they're the visible tell. When
	# an ambush nebula is chosen, anchor them around IT (not the pack centre) so
	# they point the player at the right cloud; otherwise hold the pack line.
	var frig_cx: float = float(ambush_nebula["center"].x) if not ambush_nebula.is_empty() else cx
	var frig_cy: float = float(ambush_nebula["center"].y) if not ambush_nebula.is_empty() else cy
	for i in frigates:
		var spread := (float(i) - float(frigates - 1) * 0.5) * 160.0
		var pos := Vector2(frig_cx + rng.randf_range(-300, 300), frig_cy + spread + rng.randf_range(-30, 30))
		pos = pos.clamp(Vector2(100, 100), Vector2(TV.WORLD_W - 100, TV.WORLD_H - 100))
		var f := tv._spawner._new_enemy("frigate", pos, rng)
		tv._spawner._make_aggressive(f)
	if tv._primary_id == -1:
		var u := tv._spawner._new_enemy("destroyer", Vector2(cx, cy), rng)
		tv._spawner._make_aggressive(u)
		u.is_primary_target = true
		tv._primary_id = u.id


# Pick the nebula nearest the carrier's APPROACH corridor — a point on the
# advance axis between arrival and the pack, biased so the ambush actually sits
# where the player will pass. Off-band clouds (far from the centre y-band) are
# rejected so the trap can't end up off to one side of the 8x map. Returns {}
# if no on-band nebula exists. Used by the SWEEP ambush variant.
func _pick_approach_nebula() -> Dictionary:
	var ref := Vector2(TV.WORLD_W * 0.45, TV.WORLD_H * 0.5)
	var y_band := TV.WORLD_H * 0.18
	var best: Dictionary = {}
	var best_d := INF
	for h in tv._hazards:
		if String(h["kind"]) != "nebula":
			continue
		var hc: Vector2 = h["center"]
		if absf(hc.y - TV.WORLD_H * 0.5) > y_band:
			continue   # off the advance band — player would never pass it
		var d: float = (hc - ref).length_squared()
		if d < best_d:
			best_d = d
			best = h
	return best


# Sample a position inside the nebula silhouette by rolling within the radius
# and confirming via _in_nebula. Caps attempts so this never spins forever;
# returns the nebula centre on exhaustion.
func _sample_inside_nebula(neb: Dictionary, rng: RandomNumberGenerator) -> Vector2:
	var c: Vector2 = neb["center"]
	var r: float   = neb["radius"]
	for _attempt in 24:
		var ang := rng.randf() * TAU
		var dist: float = sqrt(rng.randf()) * r * 0.8
		var p := c + Vector2(cos(ang), sin(ang)) * dist
		if tv._in_nebula(p):
			return p
	return c


func _spawn_defend() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(tv._mission.target_sector_idx if tv._mission else 11))
	# Bastion anchored left-of-centre (Hybrid pull-left): the carrier arrives at
	# x≈1415 and the station was pinned at world-centre (x≈9900) — ~8.5k px away,
	# so waves battered it before the player could arrive. DEFEND_BASTION_AX brings
	# the stand within a short cruise while leaving a "push in to relieve it" beat.
	var center := Vector2(TV.WORLD_W * Balance.DEFEND_BASTION_AX, TV.WORLD_H * 0.5)
	# Critical-DEFEND (HQ-adjacent under heavy push) is a fortified, four-wave
	# stand. Standard-DEFEND (any friendly sector losing ground) is the
	# baseline three-wave fight with thinner garrison.
	var is_critical: bool = tv._mission != null and tv._mission.is_critical

	# Stationary space station at sector centre. Critical-DEFEND adds 30%
	# to the station's effective hull pool — HQ approach is a fortified
	# bastion, not just a depot cluster.
	var st := TV.TUnit.new()
	st.id = tv._next_id; tv._next_id += 1
	st.team = 0
	st.faction = tv._factions._side_faction(0)
	st.unit_type = "station"
	st.is_station = true
	st.position = center
	st.hull = 1.0
	st.initial_hull = 1.0
	if is_critical:
		# Effective +30% hull. Hull is capped at 1.0 in repair logic, so we
		# scale incoming damage instead of raising the ceiling.
		st.hull_damage_mul = 1.0 / 1.3
	st.speed = 0.0
	st.accel = 0.0
	st.turn_rate = 0.0
	st.attack_power = 0.55
	st.defense = 0.04   # evasion — huge stationary fortress, very easy to hit
	st.attack_range = 180.0
	st.detect_range = 200.0
	tv._factions._populate_weapons(st)
	tv._units[st.id] = st
	tv._station_id = st.id

	# Supply depots scattered around the station. Worth defending: more than
	# half lost = mission fail. Critical-DEFEND uses a tighter 2-depot ring
	# (HQ approach is fortified, not sprawling); standard uses 2-3.
	tv._depot_ids.clear()
	var depot_count: int = 2 if is_critical else rng.randi_range(2, 3)
	tv._depot_initial_count = depot_count
	for i in depot_count:
		var theta: float = rng.randf_range(0.0, TAU) + float(i) * TAU / float(depot_count)
		# Ring scaled up for 8x-map legibility (was 420–560 on the small map).
		var dist: float = rng.randf_range(1400.0, 1900.0)
		var dpos := center + Vector2(cos(theta), sin(theta)) * dist
		var d := TV.TUnit.new()
		d.id = tv._next_id; tv._next_id += 1
		d.team = 0
		d.faction = tv._factions._side_faction(0)
		d.unit_type = "transport"
		d.is_escort_target = true
		d.position = dpos
		d.destination = dpos
		d.hull = 1.0
		d.initial_hull = 1.0
		d.speed = 0.0
		d.accel = 0.0
		d.turn_rate = 0.0
		d.attack_power = 0.0
		d.defense = 0.10   # evasion — parked depot, sitting target
		d.attack_range = 0.0
		d.detect_range = 200.0
		tv._units[d.id] = d
		tv._depot_ids.append(d.id)

	# NPC garrison — sector's friendly fleet stages around the station.
	# Standard-DEFEND thins garrison ~30% (sector is being lost — fewer
	# survivors are still able to fight). Critical-DEFEND keeps full strength.
	var ffleet := tv._mission.friendly_fleet_snapshot if tv._mission else {}
	var garrison_thin: float = 1.0 if is_critical else 0.7
	var garrison_idx := 0
	for entry in [["cruisers", "cruiser"], ["destroyers", "destroyer"], ["frigates", "frigate"]]:
		var key: String = entry[0]
		var ftype: String = entry[1]
		var raw: int = int(ffleet.get(key, 0))
		var count: int = raw if is_critical else roundi(float(raw) * garrison_thin)
		for i in count:
			var theta: float = float(garrison_idx) * 0.9 + rng.randf_range(-0.2, 0.2)
			# Garrison ring scaled up for 8x-map legibility (was 220–360).
			var dist: float = rng.randf_range(750.0, 1100.0)
			var pos := center + Vector2(cos(theta), sin(theta)) * dist
			pos = pos.clamp(Vector2(200, 200), Vector2(TV.WORLD_W - 200, TV.WORLD_H - 200))
			_new_npc_friendly(ftype, pos, rng)
			garrison_idx += 1

	# Wave composition — derived from the sector's enemy fleet snapshot.
	# Critical-DEFEND distributes the same enemy count across 4 waves with a
	# heavier boss (cruiser + previous content); standard-DEFEND uses 3.
	tv._wave_data = _build_defend_waves(rng, is_critical)
	tv._wave_num = 0
	tv._wave_timer = 6.0   # First wave after 6 s
	tv._command_target_id = -1


func _build_defend_waves(_rng: RandomNumberGenerator, is_critical: bool = false) -> Array:
	# Pulls totals from the mission's enemy_fleet_snapshot, then distributes
	# them across waves. The final wave inherits any remainder so the climax
	# is always the heaviest. If the sector has no cruisers, a boss cruiser
	# is still spawned in the final wave as the command target (sector intel
	# guesses wrong — the enemy concentrated capitals for this assault).
	# Critical-DEFEND uses 4 waves (probe / push / pincer / boss) and bumps
	# the boss wave with an extra cruiser; standard-DEFEND uses 3.
	var efleet := tv._mission.enemy_fleet_snapshot if tv._mission else {}
	var f_total: int = maxi(int(efleet.get("frigates", 0)), 4)
	var d_total: int = maxi(int(efleet.get("destroyers", 0)), 2)
	var c_total: int = int(efleet.get("cruisers", 0))

	var waves: Array = []
	if is_critical:
		# 4-wave critical: probe / push / pincer / boss. Frigate split
		# 25/25/25/25, destroyers 0/0/50/50, cruisers all in boss + extra.
		waves = [
			{"frigates": 0, "destroyers": 0, "cruisers": 0},
			{"frigates": 0, "destroyers": 0, "cruisers": 0},
			{"frigates": 0, "destroyers": 0, "cruisers": 0},
			{"frigates": 0, "destroyers": 0, "cruisers": 0, "command": true},
		]
		var f0: int = maxi(f_total / 4, 1)
		var f1: int = maxi(f_total / 4, 1)
		var f2: int = maxi(f_total / 4, 1)
		waves[0]["frigates"] = f0
		waves[1]["frigates"] = f1
		waves[2]["frigates"] = f2
		waves[3]["frigates"] = maxi(f_total - f0 - f1 - f2, 1)
		var d2: int = maxi(d_total / 2, 1)
		waves[2]["destroyers"] = d2
		waves[3]["destroyers"] = maxi(d_total - d2, 1)
		# Boss wave: previous content + 1 extra cruiser (Phase-2 spec).
		waves[3]["cruisers"] = maxi(c_total, 1) + 1
		return waves

	# Standard 3-wave path (legacy behaviour preserved).
	waves = [
		{"frigates": 0, "destroyers": 0, "cruisers": 0},
		{"frigates": 0, "destroyers": 0, "cruisers": 0},
		{"frigates": 0, "destroyers": 0, "cruisers": 0, "command": true},
	]
	# Frigates: 30 / 30 / 40
	waves[0]["frigates"] = maxi(f_total / 3, 1)
	waves[1]["frigates"] = maxi(f_total / 3, 1)
	waves[2]["frigates"] = f_total - int(waves[0]["frigates"]) - int(waves[1]["frigates"])
	# Destroyers: 0 / 50 / 50
	waves[1]["destroyers"] = maxi(d_total / 2, 1)
	waves[2]["destroyers"] = maxi(d_total - int(waves[1]["destroyers"]), 1)
	# Cruisers: all in wave 3, plus the guaranteed command cruiser
	waves[2]["cruisers"] = maxi(c_total, 1)
	return waves


func _spawn_recon(fleet: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = TV.SimRand.mix([tv._sector_seed(), 15])

	# Three scan nodes in an equilateral triangle, recentred left-of-centre
	# (Hybrid pull-left): was 0.60·W (~10.5k px from the x≈1415 arrival, so the
	# hidden-node reveal game only began after a long empty crawl). Ring widened
	# to ~2400 px so the three nodes are a deliberate patrol, not a clump.
	var center := Vector2(TV.WORLD_W * 0.32, TV.WORLD_H * 0.5)
	var ring_r := 2400.0
	var rotation := rng.randf_range(0.0, TAU)
	for i in 3:
		var theta: float = rotation + float(i) * TAU / 3.0
		var pos := center + Vector2(cos(theta), sin(theta)) * ring_r
		pos = pos.clamp(Vector2(1130, 1130), Vector2(TV.WORLD_W - 1700, TV.WORLD_H - 1130))
		tv._scan_nodes.append({
			"center": pos,
			"radius": Balance.SCAN_NODE_RADIUS,
			"progress": 0.0,
			"done": false,
			# Hidden by default — players must surface nodes by Scout/Stealth
			# Fighter detect sweep or Active Ping. Closest-to-carrier seed is
			# revealed below so the player has a starting handle.
			"revealed": false,
		})

	# Reveal the node closest to the player carrier so the mission has a
	# starting beacon. Other two stay hidden until detected or pinged.
	if tv._scan_nodes.size() > 0:
		var seed_pos := Vector2(TV.WORLD_W * 0.5, TV.WORLD_H * 0.5)
		var seed_carrier: TV.TUnit = tv._mission_owner_carrier()
		if seed_carrier != null:
			seed_pos = seed_carrier.position
		var nearest_idx := 0
		var nearest_d2: float = INF
		for i in tv._scan_nodes.size():
			var npos: Vector2 = tv._scan_nodes[i]["center"]
			var d2: float = seed_pos.distance_squared_to(npos)
			if d2 < nearest_d2:
				nearest_d2 = d2
				nearest_idx = i
		tv._scan_nodes[nearest_idx]["revealed"] = true

	# Hunters spawn in an arc on the cluster's FAR (deep-map) side so they read as
	# the sector closing on the scan from the interior — denser than the old
	# whole-map scatter (counts ×1.4), staggered via search_repath_timer into
	# loose waves the player threads rather than a wall. ai_state = "hunt".
	var hunt_x0: float = center.x
	var hunt_x1: float = TV.WORLD_W * 0.75
	var hunt_y0: float = center.y - TV.WORLD_H * 0.25
	var hunt_y1: float = center.y + TV.WORLD_H * 0.25
	var frigates: int = maxi(roundi(float(maxi(int(fleet.get("frigates", 0)), 1)) * 1.4), 2)
	for i in frigates:
		var pos := Vector2(rng.randf_range(hunt_x0, hunt_x1), rng.randf_range(hunt_y0, hunt_y1))
		var u := tv._spawner._new_enemy("frigate", tv._clamp_world(pos), rng)
		u.is_stealth = true
		u.ai_state = "hunt"
		u.search_repath_timer = rng.randf_range(0.0, 4.0)  # phase-stagger
	var destroyers: int = roundi(float(int(fleet.get("destroyers", 0))) * 1.4)
	for i in destroyers:
		var pos := Vector2(rng.randf_range(hunt_x0, hunt_x1), rng.randf_range(hunt_y0, hunt_y1))
		var u := tv._spawner._new_enemy("destroyer", tv._clamp_world(pos), rng)
		u.ai_state = "hunt"
		u.search_repath_timer = rng.randf_range(0.0, 4.0)


func _spawn_battle() -> void:
	# Fleet-on-fleet engagement. Enemies anchor on the right side (their usual
	# spawn corridor); friendly NPC capitals from the sector's friendly_fleet
	# stage in a forward line ahead of the carrier. The carrier and player
	# wings fly in from the left as normal. Archetype tweaks the layout —
	# CARRIER_DUEL widens the gap so carriers can launch first; CRUISER_LINE
	# stacks capitals abreast for a broadside engagement.
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(tv._mission.target_sector_idx if tv._mission else 7))

	var archetype: int = tv._mission.archetype if tv._mission else Balance.BATTLE_MIXED_SCRAP

	# Enemy side — same layout as _spawn_enemy_fleet, primary = first capital.
	var efleet := _cap_sector_fleet(tv._mission.enemy_fleet_snapshot if tv._mission \
		else {"cruisers": 1, "destroyers": 2, "frigates": 2})

	# Per-archetype anchor x (Hybrid pull-left). The lines used to anchor ~12.7–
	# 13.9k px apart (enemy at WORLD_W-1700 / 0.85·W, friendly at 5380 / 0.15·W),
	# so two capital lines crawled toward each other for ~200 s and the carrier
	# (far left) never joined. Now both stage in the left third near arrival:
	# MIXED/CRUISER ~2.8k px apart (legible "two walls collide"); CARRIER_DUEL
	# keeps a bounded ~4.1k px gap so force-launched wings actually arrive.
	var ex: float
	match archetype:
		Balance.BATTLE_CARRIER_DUEL:
			ex = 6500.0
		_:
			ex = 5200.0
	var ey := TV.WORLD_H * 0.5
	var primary_set := false
	# Layout entries: [class_key, anchor_x, anchor_y, row_spread_y]
	# CRUISER_LINE flips to a broadside formation — capitals abreast on a
	# perpendicular line at the anchor x, frigates pushed 400 px forward as
	# outriders. Other archetypes use the legacy column layout (capitals near
	# the anchor, frigates trailing rear). row_spread_y controls the
	# perpendicular gap between same-class siblings.
	var enemy_layout: Array
	if archetype == Balance.BATTLE_CRUISER_LINE:
		enemy_layout = [
			["carriers",         ex,         ey, 360.0],
			["support_carriers", ex,         ey, 360.0],
			["cruisers",         ex,         ey, 360.0],
			["destroyers",       ex - 200.0, ey, 360.0],
			["frigates",         ex - 400.0, ey, 420.0],   # outriders ahead of the line
		]
	else:
		# Legacy MIXED_SCRAP / CARRIER_DUEL column layout. row_spread_y is 200
		# everywhere here (matches the pre-archetype hard-coded value).
		enemy_layout = [
			["carriers",         ex + 150.0, ey, 200.0],
			["support_carriers", ex +  75.0, ey, 200.0],
			["cruisers",         ex,         ey, 200.0],
			["destroyers",       ex - 300.0, ey, 200.0],
			["frigates",         ex - 550.0, ey, 200.0],
		]
	# Track every enemy carrier we mint so we can force-launch their hangars
	# in CARRIER_DUEL — we override the normal trigger-range gate so wings are
	# in the air at t=0 instead of waiting for the player line to close.
	var enemy_carriers: Array = []   # Array[TUnit] — plain Array because TUnit is an inner class
	# CARRIER_DUEL forces the carrier itself to be the primary target —
	# overrides the default "first capital spawned wins primary" pick.
	var force_primary_carrier := (archetype == Balance.BATTLE_CARRIER_DUEL)
	for u: TV.TUnit in _lay_fleet_line(efleet, "enemy", enemy_layout, rng):
		tv._spawner._make_aggressive(u)   # close the gap and engage the friendly line
		if u.unit_type == "carrier":
			enemy_carriers.append(u)
		# Default primary pick: first capital. CARRIER_DUEL skips this so
		# the carrier itself can claim the slot below.
		if not primary_set and not force_primary_carrier:
			u.is_primary_target = true
			tv._primary_id = u.id
			primary_set = true
	# CARRIER_DUEL: promote the (first) enemy carrier to primary target.
	if force_primary_carrier and not enemy_carriers.is_empty():
		var carrier: TV.TUnit = enemy_carriers[0]
		carrier.is_primary_target = true
		tv._primary_id = carrier.id
		primary_set = true
	if not primary_set:
		var u := tv._spawner._new_enemy("cruiser", Vector2(ex, ey), rng)
		u.ai_state = "advance"
		u.is_aggressive = true
		u.is_primary_target = true
		tv._primary_id = u.id

	# Friendly NPC line — staged just ahead of the carrier arrival (x≈1415) so
	# the carrier and its air wing are in support range of the clash (Hybrid
	# pull-left). Same anchor for all archetypes; the enemy ex sets the gap.
	var ffleet: Dictionary = _cap_sector_fleet(
		tv._mission.friendly_fleet_snapshot if tv._mission else {})
	var fx := 2400.0
	var fy := TV.WORLD_H * 0.5
	var friendly_layout: Array
	if archetype == Balance.BATTLE_CRUISER_LINE:
		friendly_layout = [
			["carriers",         fx,         fy, 360.0],
			["support_carriers", fx,         fy, 360.0],
			["cruisers",         fx,         fy, 360.0],
			["destroyers",       fx + 200.0, fy, 360.0],
			["frigates",         fx + 400.0, fy, 420.0],   # outriders ahead of the line
		]
	else:
		# Legacy MIXED_SCRAP / CARRIER_DUEL column layout. row_spread_y = 200
		# matches the pre-archetype hard-coded value.
		friendly_layout = [
			["carriers",         fx - 150.0, fy, 200.0],
			["support_carriers", fx -  75.0, fy, 200.0],
			["cruisers",         fx,         fy, 200.0],
			["destroyers",       fx + 250.0, fy, 200.0],
			["frigates",         fx + 500.0, fy, 200.0],
		]
	_lay_fleet_line(ffleet, "friendly", friendly_layout, rng)

	# CARRIER_DUEL: force every enemy carrier to launch its full hangar at
	# t=0 instead of waiting for the standard trigger-range gate. The player
	# carrier (NPC carrier on the friendly side, if any) is left alone — its
	# hangar runs on its own schedule.
	if archetype == Balance.BATTLE_CARRIER_DUEL:
		for carrier: TV.TUnit in enemy_carriers:
			_force_launch_enemy_hangar(carrier)


# Force-launch every docked wing on an enemy carrier immediately. Used by
# BATTLE_CARRIER_DUEL so both fleets meet with their hangars in the air.
func _force_launch_enemy_hangar(parent: TV.TUnit) -> void:
	if parent.hull <= 0.0:
		return
	# Walk every wing leader (craft_idx == 0) parented to this carrier and
	# launch the whole flight via the existing launch path.
	var leaders: Array = []   # Array[TUnit] — plain Array because TUnit is an inner class
	for u: TV.TUnit in tv._units.values():
		if u.team == 1 and u.is_wing and u.craft_idx == 0 \
				and u.parent_id == parent.id \
				and u.docked and u.hull > 0.0 and u.dock_timer <= 0.0:
			leaders.append(u)
	for wing: TV.TUnit in leaders:
		tv._tc_combat._launch_enemy_wing(wing)
	# Subsequent launches (if hangar is somehow refilled) follow the normal
	# cadence; reset cooldown so the next natural launch isn't double-gated.
	parent.launch_cooldown = Balance.ENEMY_LAUNCH_INTERVAL


func _cap_sector_fleet(fleet: Dictionary) -> Dictionary:
	var total: int = 0
	for k in fleet:
		total += int(fleet.get(k, 0))
	if total <= Balance.SECTOR_FLEET_CAP:
		return fleet
	var capped := {
		"carriers": 0, "support_carriers": 0, "cruisers": 0,
		"destroyers": 0, "frigates": 0,
	}
	var remaining: int = Balance.SECTOR_FLEET_CAP
	for k in ["carriers", "support_carriers", "cruisers", "destroyers", "frigates"]:
		var have: int = int(fleet.get(k, 0))
		var take: int = mini(have, remaining)
		capped[k] = take
		remaining -= take
		if remaining <= 0:
			break
	return capped


# Lay a fleet's capital line into the arena from a per-class layout table and
# mint one TUnit per ship. Extracted from the (previously triplicated) class→
# position loop in _spawn_enemy_fleet / _spawn_battle so ambient sector spawns
# (Part 4) reuse the exact same geometry.
#
#   fleet  — class-key → count dict (frigates / destroyers / cruisers /
#            support_carriers / carriers)
#   side   — "enemy" mints team-1 capitals via _new_enemy; "friendly" mints
#            team-0 is_npc_capital mirrors via _new_npc_friendly
#   layout — Array of [class_key, anchor_x, anchor_y, row_spread_y] entries; the
#            caller controls ordering (heaviest-first sets the primary pick) and
#            per-class anchors / spreads, preserving each call site's formation.
#   rng    — seeded generator shared with the caller for replay-stable jitter.
#
# Returns the spawned units in layout order (the caller decides primary /
# aggression / posture). Position jitter and the world-edge clamp match the
# legacy loop exactly so existing mission silhouettes are unchanged.
func _lay_fleet_line(fleet: Dictionary, side: String, layout: Array,
		rng: RandomNumberGenerator) -> Array:
	var spawned: Array = []   # Array[TUnit] — plain Array because TUnit is inner
	for entry in layout:
		var count: int = fleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * float(entry[3]) + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(285, 285), Vector2(TV.WORLD_W - 285, TV.WORLD_H - 285))
			var key: String = entry[0]
			var type: String
			if key == "support_carriers":
				type = "support_carrier"
			else:
				type = key.rstrip("s")
			var u: TV.TUnit
			if side == "friendly":
				u = _new_npc_friendly(type, pos, rng)
			else:
				u = tv._spawner._new_enemy(type, pos, rng)
			spawned.append(u)
	return spawned


func _spawn_relieve() -> void:
	# RELIEVE: an allied fleet is already engaged and outnumbered. Friendlies
	# stage in mid-arena (closer to the player than BATTLE so the player can
	# reach them quickly); enemies are pushed forward right on top of the
	# friendly line, already inside detect range — combat is live the second
	# the carrier jumps in. Win = all enemies dead. Fail = all NPC friendlies
	# dead. Carrier-destroyed loss is universal (handled in _tick_mission).
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(tv._mission.target_sector_idx if tv._mission else 11))

	# Wounded-start triage RNG — seeded from the sector index alone so replays of
	# the same sector show consistent triage state but different sectors feel
	# fresh. Kept separate from `rng` (which seeds positions) so adding/removing
	# wounding logic doesn't shift formation jitter.
	var triage_rng := RandomNumberGenerator.new()
	triage_rng.seed = hash(tv._mission.target_sector_idx if tv._mission else 11)

	# Friendly NPC line — anchored just ahead of the carrier's arrival (Hybrid
	# pull-left). Was mid-arena (0.55·W ≈ 10.9k px) while the carrier arrives at
	# x≈1415, so the 25%-hull critical ally died long before the player could
	# reach it. Now the relief is a short cruise; the enemy line still spawns on
	# the deep-map side (fx + 700) pursuing toward the carrier.
	var ffleet: Dictionary = tv._mission.friendly_fleet_snapshot if tv._mission else {}
	var fx := 1415.0 + Balance.RELIEVE_ALLY_STANDOFF
	var fy := TV.WORLD_H * 0.5
	var allies: Array = []
	for entry in [
		["carriers",         fx - 150.0, fy, 120.0],
		["support_carriers", fx -  75.0, fy, 150.0],
		["cruisers",         fx,         fy, 180.0],
		["destroyers",       fx + 200.0, fy, 240.0],
		["frigates",         fx + 400.0, fy, 320.0],
	]:
		var count: int = ffleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * 200.0 + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(285, 285), Vector2(TV.WORLD_W - 285, TV.WORLD_H - 285))
			var fkey: String = entry[0]
			var ftype: String
			if fkey == "support_carriers":
				ftype = "support_carrier"
			else:
				ftype = fkey.rstrip("s")
			allies.append(_new_npc_friendly(ftype, pos, rng))

	# Wounded-start state — allies are already engaged and bloodied. Most spawn
	# at 40–85% hull; one designated "critical" ally spawns at 25%. Critical pick
	# = highest-class ally (carrier > support_carrier > cruiser > destroyer >
	# frigate); ties broken by spawn order (first spawned wins).
	var critical_idx: int = -1
	var critical_rank: int = -1
	for i in allies.size():
		var rank: int = int(Balance._RELIEVE_CRITICAL_RANK.get(allies[i].unit_type, 0))
		if rank > critical_rank:
			critical_rank = rank
			critical_idx = i
	for i in allies.size():
		var u: TV.TUnit = allies[i]
		if i == critical_idx:
			u.hull = 0.25
			u.is_critical_ally = true
		else:
			u.hull = triage_rng.randf_range(0.4, 0.85)

	# Enemy line — pushed forward into the friendly formation. Already in
	# detect range, so they spawn straight into pursue/attack. Primary target
	# = first enemy capital so the briefing arrow has something to point at.
	var efleet := tv._mission.enemy_fleet_snapshot if tv._mission \
		else {"cruisers": 2, "destroyers": 4, "frigates": 4}
	var ex := fx + 700.0
	var ey := fy
	var primary_set := false
	for entry in [
		["carriers",         ex + 150.0, ey, 120.0],
		["support_carriers", ex +  75.0, ey, 150.0],
		["cruisers",         ex,         ey, 180.0],
		["destroyers",       ex - 250.0, ey, 280.0],
		["frigates",         ex - 450.0, ey, 400.0],
	]:
		var count: int = efleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * 200.0 + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(285, 285), Vector2(TV.WORLD_W - 285, TV.WORLD_H - 285))
			var ekey: String = entry[0]
			var etype: String
			if ekey == "support_carriers":
				etype = "support_carrier"
			else:
				etype = ekey.rstrip("s")
			var u := tv._spawner._new_enemy(etype, pos, rng)
			u.ai_state = "advance"
			u.is_aggressive = true
			if not primary_set:
				u.is_primary_target = true
				tv._primary_id = u.id
				primary_set = true
	if not primary_set:
		var u := tv._spawner._new_enemy("cruiser", Vector2(ex, ey), rng)
		u.ai_state = "advance"
		u.is_aggressive = true
		u.is_primary_target = true
		tv._primary_id = u.id


func _new_npc_friendly(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TV.TUnit:
	# Mirrors _new_enemy but team 0 with is_npc_capital = true. Same stat table
	# (ENEMY_STATS) — capital ships of either side share the same tuning.
	var side_f: int = tv._factions._side_faction(0)
	var stats: Array = tv._factions._npc_stats(type, side_f)
	var u := TV.TUnit.new()
	u.id = tv._next_id; tv._next_id += 1
	u.team = 0
	tv._factions._stamp_faction(u, side_f)
	u.unit_type = type
	u.is_npc_capital = true
	u.position = pos
	u.facing = 0.0   # face the enemy line
	u.hull = 1.0
	u.initial_hull = 1.0
	u.speed = stats[0]
	u.attack_power = stats[1]
	u.defense = stats[2]
	u.attack_range = stats[3]
	u.detect_range = stats[4]
	u.patrol_center = pos
	u.patrol_radius = stats[5]
	u.accel = stats[6]
	u.turn_rate = stats[7]
	u.patrol_angle = rng.randf() * TAU
	u.ai_state = "advance"   # active battle — close on the enemy line
	u.is_aggressive = true
	tv._factions._populate_weapons(u)
	# Match _new_enemy: NPC capitals fight at their longest-weapon envelope.
	var longest_weapon_range: float = tv._spawner._max_weapon_range(u)
	if longest_weapon_range > u.attack_range:
		u.attack_range = longest_weapon_range
	tv._units[u.id] = u
	tv._factions._faction_spawned(u)
	return u


func _spawn_escort(is_resupply: bool) -> void:
	if is_resupply:
		_spawn_escort_resupply()
		return

	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = TV.SimRand.mix([tv._sector_seed(), 16])
	# Lane shortened to the left third (Hybrid): RESUPPLY_LANE_END_FRAC·W instead
	# of crossing the whole 19k-px map (a ~3-minute crawl that implicitly required
	# time-accel). Fictionally correct too — supply is pushed INTO the contested
	# sector, not across the entire enemy hemisphere.
	var start_pos := Vector2(620.0, TV.WORLD_H * 0.5 + rng.randf_range(-100, 100))
	var dest_pos  := Vector2(TV.WORLD_W * Balance.RESUPPLY_LANE_END_FRAC, TV.WORLD_H * 0.5 + rng.randf_range(-80, 80))
	tv._escort_dest = dest_pos

	var et := TV.TUnit.new()
	et.id = tv._next_id; tv._next_id += 1
	et.team = 0
	et.faction = tv._factions._side_faction(0)
	et.unit_type = "transport"
	et.is_escort_target = true
	et.position = start_pos
	et.destination = dest_pos
	et.hull = 1.0
	et.initial_hull = 1.0
	et.speed = 130.0
	et.accel = 60.0
	et.turn_rate = 0.8
	et.attack_power = 0.0
	et.defense = 0.25   # evasion — moving freighter, modest jink under fire
	et.attack_range = 0.0
	et.detect_range = 200.0
	tv._units[et.id] = et
	tv._escort_id = et.id

	# Blocking enemy along the route (single block for ESCORT non-resupply)
	for i in 2:
		var t := float(i + 1) / 3.0
		var ex: float = lerp(start_pos.x, dest_pos.x, t)
		var pos := Vector2(ex, TV.WORLD_H * 0.5 + rng.randf_range(-220, 220))
		pos = pos.clamp(Vector2(100, 100), Vector2(TV.WORLD_W - 100, TV.WORLD_H - 100))
		tv._spawner._new_enemy("destroyer" if i == 0 else "frigate", pos, rng)
	# Intercept frigates near destination. Deterministic count (Agent #5) — the
	# surrounding positions already draw from the sector-seeded `rng`; only the
	# count was a bare randi_range.
	for _i in TV.SimRand.randi_range_key(TV.SimRand.mix([tv._sector_seed(), 17]), 2, 3):
		var pos := Vector2(
			dest_pos.x + rng.randf_range(-400, -80),
			dest_pos.y + rng.randf_range(-300, 300)
		)
		pos = pos.clamp(Vector2(100, 100), Vector2(TV.WORLD_W - 100, TV.WORLD_H - 100))
		tv._spawner._new_enemy("frigate", pos, rng)


# ESCORT_RESUPPLY — 3-transport friendly convoy from the player corridor toward
# a destination jump point on the enemy side of the sector. Spawns enemies on a
# seeded ambush schedule keyed on the target sector index: half of the sector's
# nebulas hide a frigate at the edge nearest the route, plus a destroyer
# anchor block at the route midpoint and 2-3 frigates near the destination.
# When the map has no nebulas (rare; _spawn_hazards always tries) we fall back
# to the static block layout the legacy path used.
func _spawn_escort_resupply() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(tv._mission.target_sector_idx if tv._mission else 17))

	# Lane shortened to the left third (Hybrid) — see _spawn_escort. ~7.7k px at
	# ~130 px/s ≈ 60 s: a tense gauntlet, not a cross-map commute.
	var start_pos := Vector2(620.0, TV.WORLD_H * 0.5 + rng.randf_range(-100, 100))
	var dest_pos  := Vector2(TV.WORLD_W * Balance.RESUPPLY_LANE_END_FRAC, TV.WORLD_H * 0.5 + rng.randf_range(-80, 80))
	tv._escort_dest = dest_pos

	# Spawn 3 transports in column, 220 px apart, all bound for the destination.
	# craft_idx == 0 is the lead — flagged is_escort_target so the existing
	# top-bar / minimap / inspect code targets the convoy as one entity.
	var dir := (dest_pos - start_pos).normalized()
	tv._resupply_transport_ids.clear()
	tv._resupply_delivered = 0
	tv._resupply_lost = 0
	for i in Balance.RESUPPLY_CONVOY_SIZE:
		var pos := start_pos - dir * float(i) * 220.0
		var t := TV.TUnit.new()
		t.id = tv._next_id; tv._next_id += 1
		t.team = 0
		t.faction = tv._factions._side_faction(0)
		t.unit_type = "transport"
		t.is_escort_target = true
		t.position = pos
		t.destination = dest_pos
		t.facing = dir.angle()
		t.hull = 1.0
		t.initial_hull = 1.0
		t.speed = 130.0   # outruns the carrier → forward-screen vs trail-guard choice
		t.accel = 60.0
		t.turn_rate = 0.8
		t.attack_power = 0.0
		t.defense = 0.25
		t.attack_range = 0.0
		t.detect_range = 200.0
		tv._units[t.id] = t
		tv._resupply_transport_ids.append(t.id)
	# Lead transport carries the legacy escort id so HUD primary-target tracking
	# (top bar, escort marker) keeps pointing at the convoy spearhead.
	tv._escort_id = tv._resupply_transport_ids[0]

	# Hazard-driven ambush schedule. Seeded RNG (above) so the same sector
	# always yields the same ambush layout; lets a player who failed once
	# learn the trap on a retry.
	var nebula_centers: Array[Vector2] = []
	var nebula_radii: Array[float] = []
	for h in tv._hazards:
		if String(h["kind"]) == "nebula":
			nebula_centers.append(h["center"] as Vector2)
			nebula_radii.append(float(h["radius"]))

	var any_nebula_ambush := false
	if not nebula_centers.is_empty():
		# For each nebula on the map, 50% chance to plant a frigate inside, at
		# the blob edge nearest the convoy route. The frigate detect range is
		# halved (mirrors the NEBULA_SENSOR_MULT obscuration the player gets)
		# so the convoy can slip past unless it strays close. ai_state stays
		# "patrol" with patrol_center inside the cloud — the existing capital
		# AI flips to pursue once detect_range catches a target, giving the
		# ambush the desired "lurk then pounce" feel without a new state.
		var nebula_ambush_count := 0
		for i in nebula_centers.size():
			if nebula_ambush_count >= 2:
				break   # cap nebula ambushers so difficulty-3 stays difficulty-3
			if rng.randf() >= 0.5:
				continue
			var nc: Vector2 = nebula_centers[i]
			var nr: float = nebula_radii[i]
			# Project the nebula centre onto the route line (start → dest).
			var route_pt := _closest_point_on_segment(start_pos, dest_pos, nc)
			# Lane-band guard: on the shortened lane most of the 8x map's nebulas
			# are nowhere near the route, so only ambush from clouds the convoy
			# actually passes through.
			if route_pt.distance_to(nc) > nr + 400.0:
				continue
			# Pick the edge point nearest the route. Clamp to a reduced radius so
			# the spawn lands solidly inside the cloud, not hugging the rim.
			var to_route := route_pt - nc
			var inset_r: float = maxf(0.0, nr - 80.0)
			var spawn_pos := nc
			if to_route.length() > 0.01:
				spawn_pos = nc + to_route.normalized() * inset_r
			spawn_pos = spawn_pos.clamp(Vector2(100, 100),
				Vector2(TV.WORLD_W - 100, TV.WORLD_H - 100))
			var f := tv._spawner._new_enemy("frigate", spawn_pos, rng)
			f.detect_range *= Balance.NEBULA_SENSOR_MULT
			f.patrol_center = spawn_pos
			f.patrol_radius = minf(f.patrol_radius, maxf(60.0, inset_r * 0.5))
			f.ai_state = "patrol"
			any_nebula_ambush = true
			nebula_ambush_count += 1

	if any_nebula_ambush:
		# Three staged pressure beats along the (now short) lane so the gauntlet
		# stays live between the nebula ambushes instead of one mid-route block:
		#   t≈0.30 — frigate pair (first contact)
		#   t≈0.55 — destroyer (the "punch through or screen" decision)
		#   t≈0.85 — 2-3 frigates as the final block at the destination
		for _i in 2:
			var b1 := start_pos.lerp(dest_pos, 0.30) \
				+ Vector2(rng.randf_range(-160.0, 160.0), rng.randf_range(-260.0, 260.0))
			tv._spawner._new_enemy("frigate", tv._clamp_world(b1), rng)
		var mid := start_pos.lerp(dest_pos, 0.55)
		mid.y += rng.randf_range(-220.0, 220.0)
		tv._spawner._new_enemy("destroyer", tv._clamp_world(mid), rng)
		var final_block := rng.randi_range(2, 3)
		for _i in final_block:
			var pos := dest_pos + Vector2(
				rng.randf_range(-400.0, -80.0),
				rng.randf_range(-300.0, 300.0)
			)
			tv._spawner._new_enemy("frigate", tv._clamp_world(pos), rng)
	else:
		# No nebulas on the map — fall back to the static block layout the
		# legacy escort path used so the mission still has bite.
		for i in 3:
			var t: float = float(i + 1) / 4.0
			var ex: float = lerp(start_pos.x, dest_pos.x, t)
			var pos := Vector2(ex, TV.WORLD_H * 0.5 + rng.randf_range(-220.0, 220.0))
			pos = pos.clamp(Vector2(100, 100),
				Vector2(TV.WORLD_W - 100, TV.WORLD_H - 100))
			tv._spawner._new_enemy("destroyer" if i == 0 else "frigate", pos, rng)
		for _i in rng.randi_range(2, 3):
			var pos := Vector2(
				dest_pos.x + rng.randf_range(-400.0, -80.0),
				dest_pos.y + rng.randf_range(-300.0, 300.0)
			)
			pos = pos.clamp(Vector2(100, 100),
				Vector2(TV.WORLD_W - 100, TV.WORLD_H - 100))
			tv._spawner._new_enemy("frigate", pos, rng)


# Closest point on segment AB to P. Used by _spawn_escort_resupply to find the
# nebula-edge spawn point nearest the convoy route.
func _closest_point_on_segment(a: Vector2, b: Vector2, p: Vector2) -> Vector2:
	var ab := b - a
	var len2 := ab.length_squared()
	if len2 <= 0.0001:
		return a
	var t := clampf((p - a).dot(ab) / len2, 0.0, 1.0)
	return a + ab * t


# LOGISTIC_STRIKE — enemy supply convoy crossing the sector. The transports
# (team 1) move in column from a jump-in point on the right side toward a
# jump-out point further along the same enemy edge, escorted by a destroyer
# and a pair of frigates.
#
# Tiered outcome (see docs/mission-types.md #7):
# the mission ends as soon as every transport is gone (destroyed or escaped);
# the count of destroyed non-decoy transports drives outcome_tier 0–3 and the
# scaled production debit applied to the sector.
#
# Convoy composition is driven by `_mission.archetype`:
#   0 — 3× PLAIN
#   1 — 1× HEAVY  +  1× PLAIN +  1× FAST
#   2 — 1× HEAVY  +  1× ARMED +  1× DECOY
func _spawn_logistic_strike(_fleet: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(tv._mission.target_sector_idx if tv._mission else 13))

	# Convoy lane CROSSES the player's front-left arc (Hybrid rework): the old
	# lane lived entirely in the right half and ran diagonally AWAY toward the
	# far corner, so intercepting it from the x≈1415 arrival was an unwinnable
	# stern-chase. Now it enters upper-left-of-centre and exits mid-right, cutting
	# across the carrier's launch arc — the decision becomes "cut the line off"
	# (perpendicular intercept), not "tail-chase". Lane ≈11.8k px at ~90 px/s
	# ≈ 130 s, ample to launch wings onto a crossing vector.
	var entry := Vector2(TV.WORLD_W * 0.30, TV.WORLD_H * 0.12)
	var exit  := Vector2(TV.WORLD_W * 0.78, TV.WORLD_H * 0.62)
	tv._logistic_jump_out = exit

	tv._logistic_transport_ids.clear()
	tv._logistic_escaped = 0

	var archetype: int = tv._mission.archetype if tv._mission else 0
	var variants: Array[String] = []
	match archetype:
		1:
			variants.assign(["HEAVY", "PLAIN", "FAST"])
		2:
			variants.assign(["HEAVY", "ARMED", "DECOY"])
		_:
			variants.assign(["PLAIN", "PLAIN", "PLAIN"])
	tv._logistic_initial_count = variants.size()

	var dir := (exit - entry).normalized()
	for i in variants.size():
		var v: String = variants[i]
		# Column stagger — first transport at the front, others trail behind.
		var t: float = float(i) * 220.0
		var pos := entry - dir * t
		var u := TV.TUnit.new()
		u.id = tv._next_id; tv._next_id += 1
		u.team = 1
		u.faction = tv._factions._side_faction(1)
		u.unit_type = "transport"
		u.position = pos
		u.destination = exit
		u.facing = dir.angle()
		u.hull = 1.0
		u.initial_hull = 1.0
		u.speed = 90.0     # base; HEAVY/FAST scale off this below
		u.accel = 40.0
		u.turn_rate = 0.7
		u.attack_power = 0.0
		u.defense = 0.20   # evasion — convoy transport, light jink
		u.attack_range = 0.0
		u.detect_range = 0.0
		u.variant = v
		# Per-variant stat tweaks. ARMED also mounts a single rear-arc L_CANNON
		# below; DECOY flags itself out of the kill tally.
		match v:
			"HEAVY":
				u.hull = 2.0
				u.initial_hull = 2.0
				u.speed = 63.0    # 0.7× base
			"FAST":
				u.speed = 126.0   # 1.4× base
			"ARMED":
				# Rear cannon so the transport bites if a wing chases it on the
				# tail. Mirrors the wing rear-turret pattern from WEAPONS_TABLE
				# (see HEAVY_FIGHTER / BOMBER rear cannons). ordnance "none" —
				# the transport doesn't drain carrier stores. attack_power must
				# be > 0 for damage rolls to register.
				u.attack_power = 0.5
				u.attack_range = 240.0
				u.detect_range = 500.0
				u.weapons = [{
					"kind":         "cannon",
					"ordnance":     "none",
					"arc_center":   PI,
					"arc_half":     1.57080,   # ARC_REAR (180° total)
					"range":        240.0,
					"cd_max":       0.9,
					"cd":           0.0,
					"damage_mul":   0.5,
					"bias_capital": 1.0,
					"bias_fighter": 1.3,
					"hp_x":         0.0,
					"hp_y":         5.0,
					"torpedo_turn_mul": 1.0,
				}]
			"DECOY":
				u.is_decoy = true
		tv._units[u.id] = u
		tv._logistic_transport_ids.append(u.id)

	# Tag the lead transport as the primary mission marker so the HUD points
	# the player at the convoy.
	if not tv._logistic_transport_ids.is_empty():
		var lead: TV.TUnit = tv._units[tv._logistic_transport_ids[0]]
		lead.is_primary_target = true
		tv._primary_id = lead.id

	# Escorts — one destroyer flying alongside the column plus two frigates
	# on flank. They patrol-aggro the player's wings as soon as they enter
	# detect range. Numbers are deliberately modest: the convoy is the prize,
	# not a fleet engagement.
	var escort_anchor := entry + (exit - entry) * 0.25
	var d := tv._spawner._new_enemy("destroyer", escort_anchor + Vector2(120.0, 0.0), rng)
	tv._spawner._make_aggressive(d)
	for j in 2:
		var fpos := escort_anchor + Vector2(
			rng.randf_range(-180.0, 180.0),
			rng.randf_range(-260.0, 260.0)
		)
		var f := tv._spawner._new_enemy("frigate", fpos, rng)
		tv._spawner._make_aggressive(f)
