extends RefCounted

## Spawn: initial sector contents, ambient war presence, multiplayer
## match fleets, co-located campaign battles, player wings and enemy units.
## Moved out of TacticalView.gd (pure structural refactor). All state stays
## on the view: this helper reads and writes it through `tv`.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# ---------------------------------------------------------------------------
# Spawn
# ---------------------------------------------------------------------------

func _spawn_all() -> void:
	# Co-located campaign battle (M3): if the current sector holds another
	# commander alongside the local human, the StrategicConductor hands back a
	# BattleSpec. Must run before _resolve_local_team, which reads the roster.
	# No-op in single-commander play and in a networked match.
	_maybe_begin_co_located_battle()
	# Resolve which SIDE the local player is on before anything spawns — fog,
	# colours and the HUD all read it, and the local carrier's own team comes
	# from it. Single-player (and any team-0 peer) stays 0. (Agent #5.)
	tv._local_team = _resolve_local_team()
	if _mp_skirmish():
		# Multiplayer skirmish: spawn EVERY player's fleet in ROSTER ORDER — the same
		# order on every client. This is load-bearing, not tidiness: unit ids are
		# handed out by spawn order, and commands address units by id. Spawning
		# "mine first, then the others" (the obvious shape) gives the host and the
		# client different id assignments, so the state hash diverges on tick 0
		# and every command lands on a different unit. Caught by the two-client
		# smoke test (tests/tools/MpMatchTest.gd).
		_spawn_match_fleets()
	elif tv._battle_roster != null:
		_spawn_battle_fleets()
	else:
		# Persistent entities — minted once on first boot; guarded against re-mint
		# so a sector reload keeps the same carrier + wings.
		_spawn_carrier()
		_spawn_wings()
	# Transient battlefield — rebuilt on every sector load.
	_spawn_sector_contents()


# The per-sector transient battlefield: jump points, hazards, starfield, and the
# enemy / objective spawn. Called on first boot (via _spawn_all) and on every
# sector reload (via _load_sector) — never spawns the persistent carrier / wings.
func _spawn_sector_contents() -> void:
	# Campaign-only furniture. A networked SKIRMISH is a single tactical battle
	# on one map (spec §8): there is nowhere to travel to, no friendly base to
	# dock at, and no ambient stealth encounter to seed, so the travel jump
	# points must not exist in the first place. A networked CAMPAIGN match keeps
	# all of it, exactly like single-player (§11.7 WP4).
	if not _mp_skirmish():
		tv._missions._setup_jump_points()
		tv._missions._setup_travel_jps()
		tv._logistics._spawn_friendly_base()
	tv._tc_haz._spawn_hazards()
	tv._renderer._generate_starfield()
	tv._encounter_timer = 180.0

	# Multiplayer skirmish: the match IS the battlefield (spec §8 — v1 networked
	# play is a tactical skirmish, not a shared persistent campaign). The
	# campaign's ambient war garrison is suppressed entirely; in co-op the AI
	# fleet is built instead, and in PvP the only hulls on the map are the
	# players'. (Agent #5 / #7.) A campaign match falls through to the ambient
	# garrison + mission spawn below, like single-player.
	if _mp_skirmish():
		if NetManager.is_coop():
			tv._factions._spawn_coop_ai_fleet()
		return

	# Ambient war presence (Part 4): paint the live sector garrison from the
	# sector's enemy_fleet / friendly_fleet dicts BEFORE the mission match.
	# Mission types that mint their own complete composition return AMBIENT_NONE
	# from _sector_spawn_policy, so nothing double-spawns.
	var policy: int = _sector_spawn_policy(tv._current_sector_idx)
	if policy != TV.AMBIENT_NONE:
		_spawn_sector_fleets(tv._current_sector_idx, policy)

	# With no active mission, the ambient garrison IS the battlefield — there is
	# no objective spawn to run. (The Part 1/Part 3 designation handoff sets
	# _mission when the player arrives at a designated target.)
	if tv._mission == null:
		return

	var fleet := tv._mission.enemy_fleet_snapshot
	var mtype: MissionData.MissionType = tv._mission.mission_type

	match mtype:
		MissionData.MissionType.STRIKE, MissionData.MissionType.CARRIER_STRIKE:
			_spawn_enemy_fleet(fleet)
		MissionData.MissionType.INTERCEPT:
			tv._mission_spawns._spawn_intercept(fleet)
		MissionData.MissionType.SWEEP:
			tv._mission_spawns._spawn_sweep(fleet)
		MissionData.MissionType.DEFEND:
			tv._mission_spawns._spawn_defend()
		MissionData.MissionType.RECON:
			tv._mission_spawns._spawn_recon(fleet)
		MissionData.MissionType.ESCORT:
			tv._mission_spawns._spawn_escort(false)
		MissionData.MissionType.ESCORT_RESUPPLY:
			tv._mission_spawns._spawn_escort(true)
		MissionData.MissionType.BATTLE:
			tv._mission_spawns._spawn_battle()
		MissionData.MissionType.RELIEVE:
			tv._mission_spawns._spawn_relieve()
		MissionData.MissionType.LOGISTIC_STRIKE:
			tv._mission_spawns._spawn_logistic_strike(fleet)
		_:
			_spawn_enemy_fleet(fleet)


# ---------------------------------------------------------------------------
# Ambient war presence (Part 4)
# ---------------------------------------------------------------------------

# Decide how the carrier's current sector should paint its standing garrison.
# Mission types that already mint a complete composition (BATTLE / RELIEVE /
# SWEEP / INTERCEPT / LOGISTIC_STRIKE / RECON / DEFEND) return AMBIENT_NONE so
# the ambient pass doesn't double-spawn on top of the scripted mission set.
# Otherwise the policy keys off the sector's control state: contested sectors
# show both garrisons (AMBIENT_FULL), enemy-held sectors show the enemy garrison,
# friendly-held sectors show the allied garrison.
func _sector_spawn_policy(sector_idx: int) -> int:
	if sector_idx < 0 or sector_idx >= WarStateManager.sectors.size():
		return TV.AMBIENT_NONE
	# A designated/active mission that builds its own fleet owns the spawn.
	if tv._mission != null:
		match tv._mission.mission_type:
			MissionData.MissionType.BATTLE, \
			MissionData.MissionType.RELIEVE, \
			MissionData.MissionType.SWEEP, \
			MissionData.MissionType.INTERCEPT, \
			MissionData.MissionType.LOGISTIC_STRIKE, \
			MissionData.MissionType.RECON, \
			MissionData.MissionType.DEFEND:
				return TV.AMBIENT_NONE
	var s: SectorData = WarStateManager.sectors[sector_idx]
	match s.control:
		SectorData.SectorControl.CONTESTED:
			return TV.AMBIENT_FULL
		SectorData.SectorControl.ENEMY:
			return TV.AMBIENT_ENEMY_ONLY
		SectorData.SectorControl.FRIENDLY:
			return TV.AMBIENT_FRIENDLY_ONLY
		_:
			return TV.AMBIENT_NONE


# Paint a sector's standing garrison onto the tactical map from its SectorData
# fleet dicts. Reads enemy_fleet / friendly_fleet, caps each side at
# SECTOR_FLEET_CAP, and lays them via the shared _lay_fleet_line primitive
# (enemy on the right anchor, friendly NPC on the left). Aggression by control:
#   FRIENDLY  — allied garrison quiet/defensive (patrol; enemies absent)
#   CONTESTED — both sides aggressive (the front is live)
#   ENEMY     — enemy garrison defensive (patrol; allies absent)
# Ambient spawns set NO is_primary_target — there is no objective here, just the
# living war. RNG is seeded from hash(sector_idx) for replay stability.
func _spawn_sector_fleets(sector_idx: int, policy: int) -> void:
	if sector_idx < 0 or sector_idx >= WarStateManager.sectors.size():
		return
	var s: SectorData = WarStateManager.sectors[sector_idx]
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(sector_idx)

	# Enemy garrison — right anchor, same column geometry as _spawn_enemy_fleet.
	if policy == TV.AMBIENT_FULL or policy == TV.AMBIENT_ENEMY_ONLY:
		var efleet: Dictionary = tv._mission_spawns._cap_sector_fleet(s.enemy_fleet)
		var ex := TV.WORLD_W - 1700.0
		var ey := TV.WORLD_H * 0.5
		var enemies := tv._mission_spawns._lay_fleet_line(efleet, "enemy", [
			["carriers",         ex + 150.0, ey, 200.0],
			["support_carriers", ex +  75.0, ey, 200.0],
			["cruisers",         ex,         ey, 200.0],
			["destroyers",       ex - 300.0, ey, 200.0],
			["frigates",         ex - 550.0, ey, 200.0],
		], rng)
		# Contested = the enemy garrison presses; enemy-held = it patrols (the
		# default ai_state from _new_enemy), defending the sector.
		if policy == TV.AMBIENT_FULL:
			for u: TV.TUnit in enemies:
				_make_aggressive(u)

	# Friendly NPC garrison — left anchor, mirror geometry of the BATTLE line.
	if policy == TV.AMBIENT_FULL or policy == TV.AMBIENT_FRIENDLY_ONLY:
		var ffleet: Dictionary = tv._mission_spawns._cap_sector_fleet(s.friendly_fleet)
		var fx := 5380.0
		var fy := TV.WORLD_H * 0.5
		var allies := tv._mission_spawns._lay_fleet_line(ffleet, "friendly", [
			["carriers",         fx - 150.0, fy, 200.0],
			["support_carriers", fx -  75.0, fy, 200.0],
			["cruisers",         fx,         fy, 200.0],
			["destroyers",       fx + 250.0, fy, 200.0],
			["frigates",         fx + 500.0, fy, 200.0],
		], rng)
		# Friendly-held = the allied garrison holds quiet/defensive (patrol);
		# contested = it engages. _new_npc_friendly defaults to advance/aggressive,
		# so quiet down the friendly-only case explicitly.
		if policy == TV.AMBIENT_FRIENDLY_ONLY:
			for u: TV.TUnit in allies:
				u.ai_state = "patrol"
				u.is_aggressive = false


# ---------------------------------------------------------------------------
# Multiplayer fleets (Agent #5)
# ---------------------------------------------------------------------------

# Which side is the local player on? NetManager's roster is authoritative; in
# single-player (or before a match starts) this is 0 and nothing changes.
func _resolve_local_team() -> int:
	if tv._battle_roster != null and not _mp_skirmish():
		for cs in tv._battle_roster.commanders:
			if bool(cs.is_local_human):
				return int(cs.team)
		return 0
	if not _mp_skirmish():
		return 0
	var t: int = NetManager.team_of(NetManager.local_peer_id)
	return t if t >= 0 else 0


# Is a networked match driving this view? Referenced through the autoload
# GLOBAL rather than get_node("/root/NetManager") — the sim calls this from
# _check_mission every tick, and the path form throws once the view is detached
# from the tree (which the replay-determinism harness does deliberately).
func _mp_active() -> bool:
	return NetManager.is_active()


# Networked CAMPAIGN match, root instance only (§11.2 / §11.7 WP4): every
# client simulates every live sector, so at boot each OTHER sector holding a
# human commander gets a hidden instance, in ascending sector order, seeded from
# the same build_sector_spec the root booted from (_maybe_begin_co_located_battle).
# Which sector is the root differs per client (it is the local commander's);
# the set of live instances, and how each one booted, does not.
func _boot_campaign_instances() -> void:
	if tv._host_sector_idx >= 0 or not _mp_active() or _mp_skirmish():
		return
	var live: Array[int] = []
	for ps in GameManager.commanders():
		if bool(ps.is_bot):
			continue
		var sidx: int = int(ps.current_sector_idx)
		if sidx < 0 or sidx == tv._current_sector_idx or live.has(sidx):
			continue
		live.append(sidx)
	live.sort()
	var drv = tv._get_driver()
	for sidx: int in live:
		drv.spawn_instance(sidx, StrategicConductor.build_sector_spec(sidx))


# A networked SKIRMISH (spec §8): one map, NetManager's roster, no strategic
# layer. Every campaign surface (travel, strategic clock, overlays, friendly
# base, co-location, bot commanders, resupply) is gated on this, not on
# _mp_active(), so a networked CAMPAIGN match (§11) runs them like
# single-player. _mp_active() stays the gate for what any match must do
# differently: non-pausing overlays, no Space pause, the MP HUD panel.
func _mp_skirmish() -> bool:
	return NetManager.is_active() and not NetManager.is_campaign()


# Peers on `team`, in roster order. Single-player returns the lone local peer so
# the anchor maths below has one uniform code path.
func _peers_on_team(team: int) -> Array:
	if tv._battle_roster != null and not _mp_skirmish():
		var mates: Array = []
		for cs in tv._battle_roster.commanders:
			if int(cs.team) == team:
				mates.append(int(cs.owner_id))
		return mates
	if not _mp_skirmish():
		return [GameManager.local_peer_id] if team == 0 else []
	var out: Array = []
	for p in NetManager.players:
		if int(p["team"]) == team:
			out.append(int(p["peer_id"]))
	return out


# Deployment anchor for one player's carrier. Team 0 deploys on the left edge
# corridor (the single-player arrival lane, unchanged), team 1 mirrors it on the
# right. Within a side, players are spread evenly down the Y axis so two
# teammates don't materialise inside each other.
func _carrier_spawn_anchor(team: int, peer_id: int) -> Vector2:
	var ax: float = 1415.0 if team == 0 else TV.WORLD_W - 1415.0
	var mates: Array = _peers_on_team(team)
	var slot: int = maxi(0, mates.find(peer_id))
	var n: int = maxi(1, mates.size())
	# Centre a single player exactly on the old anchor; spread a full side over
	# the middle 60% of the map height.
	var span: float = TV.WORLD_H * 0.60
	var frac: float = 0.5 if n == 1 else float(slot) / float(n - 1)
	return Vector2(ax, TV.WORLD_H * 0.5 + (frac - 0.5) * span)


# Mint every player's carrier + wings, LOCAL INCLUDED, walking the roster in
# order. One code path for all players (no "mine" special case) is what keeps
# unit ids identical across clients — see the note in _spawn_all. Built from the
# per-peer PlayerState rosters NetManager minted deterministically from the match
# seed, so nothing crosses the wire. Guarded against re-mint so a sector reload
# keeps the same hulls.
func _spawn_match_fleets() -> void:
	if not _mp_skirmish():
		return
	for p in NetManager.players:
		var pid := int(p["peer_id"])
		if tv._carrier_ids.has(pid) and tv._units.has(tv._carrier_ids[pid]) \
				and (tv._units[tv._carrier_ids[pid]] as TV.TUnit).hull > 0.0:
			continue
		var ps: PlayerState = GameManager.player(pid)
		var carrier := _spawn_match_carrier(pid, int(p["team"]), ps)
		_spawn_match_wings(pid, int(p["team"]), ps, carrier)
		if pid == GameManager.local_peer_id:
			tv._carrier_id = carrier.id


func _spawn_match_carrier(pid: int, team: int, ps: PlayerState) -> TV.TUnit:
	var u := TV.TUnit.new()
	u.id = tv._next_id; tv._next_id += 1
	u.team = team
	tv._factions._stamp_faction(u, int(ps.faction))
	u.owner_peer_id = pid
	u.ai_controlled = false
	u.unit_type = "carrier"
	u.is_carrier = true
	u.position = _carrier_spawn_anchor(team, pid)
	u.facing = 0.0 if team == 0 else PI
	u.hull = ps.carrier_hull_pct
	u.speed = 28.0
	u.accel = 18.0
	u.turn_rate = 0.32
	var c_stats: Dictionary = GameManager.CARRIER_STATS[ps.carrier_class]
	u.attack_power = float(c_stats.get("attack", 0.45))
	u.defense = float(c_stats.get("defense", 0.10))
	u.attack_range = 160.0
	u.detect_range = 200.0
	tv._factions._apply_carrier_faction_stats(u)
	u.initial_hull = u.hull
	u.pd_bubble_charges = 1
	tv._factions._populate_weapons(u)
	tv._units[u.id] = u
	tv._factions._faction_spawned(u)
	tv._carrier_ids[pid] = u.id
	return u


# Match wings reuse _spawn_player_craft verbatim — the only difference is which
# roster they come from and which carrier/team/peer they are stamped with, so
# every airframe stat, mod, perk and ordnance path stays shared with the
# single-player fleet (no forked spawn logic to drift).
func _spawn_match_wings(pid: int, team: int, ps: PlayerState, carrier: TV.TUnit) -> void:
	var deploy: Array = ps.deployed_wing_indices
	var reserve: Array = ps.reserve_wing_indices
	var all_indices: Array = []
	for i: int in deploy:  all_indices.append([i, false])
	for i: int in reserve: all_indices.append([i, true])
	var slot := 0
	for entry in all_indices:
		var i: int = entry[0]
		if i < 0 or i >= ps.wings.size():
			continue
		var wdata: WingData = ps.wings[i]
		if not wdata.is_operational():
			continue
		var type_key: String = WingData.WingType.keys()[wdata.wing_type]
		var stats: Array = tv._factions._wing_stats(type_key, wdata.faction)
		for ci in maxi(1, wdata.craft_count):
			# _spawn_player_craft reads side / ownership straight off the parent
			# carrier, so nothing needs stamping afterwards.
			var u := _spawn_player_craft(wdata, i, type_key, stats, ci, slot,
				all_indices.size(), carrier, bool(entry[1]))
			tv._units[u.id] = u
			tv._wing_flights._register_wing_craft(u)
		slot += 1


# ---------------------------------------------------------------------------
# Co-located campaign battle (multi-commander campaign — M2/M3)
# ---------------------------------------------------------------------------

# Owner ids of the active BattleSpec's commanders, in spec order. Spec order is
# identical on every client (the conductor builds it from the synchronized
# commander registry), so it doubles as the spawn order and wing-offset slot.
func _battle_owner_ids() -> Array:
	var out: Array = []
	if tv._battle_roster == null:
		return out
	for cs in tv._battle_roster.commanders:
		out.append(int(cs.owner_id))
	return out


# Mint one carrier + wing roster per commander, reusing the multiplayer spawn
# primitives so airframe stats, ownership stamping and wing-idx offsets have a
# single code path. Every commander is a PlayerState in GameManager.players;
# the local human's flat GameManager fields are pushed into theirs first so the
# carrier spawns with the live hull / class / loadout. Guarded against re-mint
# so a sector reload keeps the same hulls.
func _spawn_battle_fleets() -> void:
	GameManager.push_local_to_state()
	var local_set := false
	for cs in tv._battle_roster.commanders:
		var pid: int = int(cs.owner_id)
		if tv._carrier_ids.has(pid) and tv._units.has(tv._carrier_ids[pid]) \
				and (tv._units[tv._carrier_ids[pid]] as TV.TUnit).hull > 0.0:
			if bool(cs.is_local_human):
				tv._carrier_id = int(tv._carrier_ids[pid])
				local_set = true
			continue
		var carrier := _spawn_battle_commander(cs, _carrier_spawn_anchor(int(cs.team), pid))
		if bool(cs.is_local_human) and not local_set:
			tv._carrier_id = carrier.id
			local_set = true
	# No local human in the roster (bot-only preview) — anchor the HUD on the
	# first friendly-side carrier so local-anchor reads don't break.
	if not local_set:
		for pid: int in _peers_on_team(0):
			if tv._carrier_ids.has(pid):
				tv._carrier_id = int(tv._carrier_ids[pid])
				break


# Mint one commander's carrier at `at` plus its wing roster. The carrier is placed
# BEFORE the wings so they form up around it. Shared by the first-boot spawn and
# the mid-session arrival path so both build an identical fleet.
func _spawn_battle_commander(cs, at: Vector2) -> TV.TUnit:
	var pid: int = int(cs.owner_id)
	var ps: PlayerState = GameManager.player(pid)
	for wd_reset: WingData in ps.wings:
		wd_reset.mission_iron_gut_used = false
	var carrier := _spawn_match_carrier(pid, int(cs.team), ps)
	carrier.position = at
	_spawn_match_wings(pid, int(cs.team), ps, carrier)
	return carrier


# Strategic → tactical handoff (frozen contract, BattleSpec.gd). Stores the
# roster so _spawn_all routes to _spawn_battle_fleets and arms the
# side-elimination terminator. The caller loads the sector (or it is loading)
# so _spawn_all paints the carriers. A second call just re-points the roster.
#
# The side-elimination terminator is armed only when the spec fields a live
# commander on BOTH sides: a lone traveller's sector, or two allies, is a roster
# (for spawning and wing offsets) but no battle — armed, it would end at once
# in a one-sided "victory".
func begin_battle(spec) -> void:
	tv._battle_roster = spec
	tv._battle_active = spec != null and _spec_side_live(spec, 0) and _spec_side_live(spec, 1)
	if spec != null and int(spec.sector_idx) >= 0:
		tv._current_sector_idx = int(spec.sector_idx)


# Owners who travelled out keep their roster slot but no longer field a side.
func _spec_side_live(spec, team: int) -> bool:
	for cs in spec.commanders:
		if tv._departed_owners.has(int(cs.owner_id)):
			continue
		if int(cs.team) == team and float(cs.carrier_hull_pct) > 0.0:
			return true
	return false


# Ask the StrategicConductor whether the current sector is a co-located battle
# (>=2 commanders here, >=1 human). Inert in a skirmish (no strategic layer) and
# whenever a roster is already set (explicit begin_battle).
#
# A networked CAMPAIGN match takes the sector spec instead (every commander here,
# a lone human too): the instance this client looks at must boot exactly like
# the same sector's hidden instance on every other client — those are spawned
# from build_sector_spec — or their unit ids and state hashes diverge on tick 0.
func _maybe_begin_co_located_battle() -> void:
	if tv._battle_roster != null or _mp_skirmish():
		return
	if not StrategicConductor.has_method("build_battle_spec"):
		return
	var spec = StrategicConductor.build_sector_spec(tv._current_sector_idx) \
		if _mp_active() else StrategicConductor.build_battle_spec(tv._current_sector_idx)
	if spec != null:
		begin_battle(spec)


# Mid-session co-location (the first-boot path above only runs from _spawn_all).
# Called after every strategic round (a bot commander may have moved into the
# human's sector) and after the human's own travel jump (the destination may
# already hold a commander). An ARRIVAL is a commander the conductor places here
# whose carrier has never been on this map (no _carrier_ids entry) — so calling
# this twice, or every round while the cluster persists, never double-spawns.
# Arrivals join a running battle; with no battle running, a new one starts only
# when both sides would field a live commander carrier (an ally passing through
# alone does not trigger a one-sided instant "victory"). Pure function of the
# synchronized commander registry + sim state. Inert in a skirmish.
func _sync_co_located_battle() -> void:
	if _mp_skirmish():
		return
	# This instance's OWN sector (not GameManager's, which is the local player's),
	# so each live sector instance the driver syncs picks up its own arrivals.
	var spec = StrategicConductor.build_battle_spec(tv._current_sector_idx)
	if spec == null:
		return
	var arrivals: Array = []
	for cs in spec.commanders:
		if not tv._carrier_ids.has(int(cs.owner_id)) \
				and GameManager.player(int(cs.owner_id)).carrier_hull_pct > 0.0:
			arrivals.append(cs)
	if arrivals.is_empty():
		return
	var starting: bool = not tv._battle_active
	if starting:
		# The battle terminator only runs while _mission_state is "active"; in the
		# 2.8 s success/failure banner window, wait — the next round retries.
		if tv._mission_state != "active" and tv._mission_state != "resolved":
			return
		if not (_battle_side_live(spec, 0, arrivals) and _battle_side_live(spec, 1, arrivals)):
			return
	_merge_battle_roster(spec, arrivals)
	begin_battle(spec)
	if starting:
		tv._mission_state = "active"
		tv._local_carrier_lost = false
	for cs in arrivals:
		var at: Vector2 = _arrival_spawn_pos(int(cs.team), int(cs.owner_id))
		_spawn_battle_commander(cs, at)
		tv.spawn_jump_fx(at, "arrival")
		tv._notif("%s JUMPED IN" % String(cs.display_name), 4.0)


# Does `team` field a live commander carrier — one already on the map with hull,
# or an arrival about to spawn (arrivals are pre-filtered to hull > 0)?
func _battle_side_live(spec, team: int, arrivals: Array) -> bool:
	for cs in spec.commanders:
		if int(cs.team) != team:
			continue
		if arrivals.has(cs):
			return true
		var c: TV.TUnit = tv._units.get(int(tv._carrier_ids.get(int(cs.owner_id), -1))) as TV.TUnit
		if c != null and c.hull > 0.0:
			return true
	return false


# Rewrite spec.commanders so roster SLOTS never move: _peer_wing_offset is the
# commander's index in the roster, and wings already on the map carry the offset
# they were minted with. Existing roster entries keep their slot (refreshed from
# the new spec when the commander is still here, so the at-entry resources the
# writeback reports are current); with no roster yet, the commanders already on
# the map (the local human, minted at slot 0) go first. Arrivals append last.
func _merge_battle_roster(spec, arrivals: Array) -> void:
	var fresh: Dictionary = {}   # owner_id -> CommanderSpec from the new spec
	for cs in spec.commanders:
		fresh[int(cs.owner_id)] = cs
	var merged: Array = []
	var seen: Dictionary = {}
	if tv._battle_roster != null:
		for old in tv._battle_roster.commanders:
			var oid: int = int(old.owner_id)
			merged.append(fresh.get(oid, old))
			seen[oid] = true
	else:
		for cs in spec.commanders:
			if tv._carrier_ids.has(int(cs.owner_id)):
				merged.append(cs)
				seen[int(cs.owner_id)] = true
	for cs in arrivals:
		if not seen.has(int(cs.owner_id)):
			merged.append(cs)
			seen[int(cs.owner_id)] = true
	spec.commanders = merged


# Where a mid-session arrival drops in: its side's deployment anchor (team 0 on
# the left edge corridor, team 1 on the right, slot-spread down Y), walked along
# the edge in ARRIVAL_CLEARANCE steps — 0, +1, -1, +2, -2 … — until no carrier
# (commander or NPC) is within ARRIVAL_CLEARANCE. Pure function of unit
# positions and the roster, so identical on every client; no RNG.
func _arrival_spawn_pos(team: int, pid: int) -> Vector2:
	var base: Vector2 = _carrier_spawn_anchor(team, pid)
	var margin: float = TV.WORLD_H * 0.1
	for k in Balance.ARRIVAL_PROBE_STEPS:
		var ring: int = ceili(float(k) / 2.0)
		var dir: float = 1.0 if k % 2 == 1 else -1.0
		var y: float = clampf(base.y + dir * float(ring) * Balance.ARRIVAL_CLEARANCE,
			margin, TV.WORLD_H - margin)
		var cand := Vector2(base.x, y)
		if _clear_of_carriers(cand, Balance.ARRIVAL_CLEARANCE):
			return cand
	return base


func _clear_of_carriers(pos: Vector2, radius: float) -> bool:
	for u: TV.TUnit in tv._units.values():
		if u.is_carrier and u.hull > 0.0 and u.position.distance_to(pos) < radius:
			return false
	return true


func _spawn_carrier() -> void:
	# Persistent: if the carrier already exists (sector reload), keep it — never
	# re-mint. Position / facing are reset by _reset_carrier_for_arrival instead.
	if tv._carrier_id in tv._units and tv._units[tv._carrier_id].hull > 0.0:
		return
	var u := TV.TUnit.new()
	u.id = tv._next_id; tv._next_id += 1
	u.team = tv._local_team
	tv._factions._stamp_faction(u, GameManager.faction)
	u.owner_peer_id = GameManager.local_peer_id   # player carrier — controlling peer (0 in SP)
	u.ai_controlled = false                       # human-commanded, whichever side
	u.unit_type = "carrier"
	u.is_carrier = true
	u.position = _carrier_spawn_anchor(u.team, GameManager.local_peer_id)
	u.facing = 0.0 if u.team == 0 else PI
	u.hull = GameManager.carrier_hull_pct
	u.speed = 28.0
	u.accel = 18.0
	u.turn_rate = 0.32
	# Pull attack/defense from the active carrier class — defense is the evasion
	# stat, smaller carriers are tougher to hit than supercarriers.
	var c_stats: Dictionary = GameManager.CARRIER_STATS[GameManager.carrier_class]
	u.attack_power = float(c_stats.get("attack", 0.45))
	u.defense = float(c_stats.get("defense", 0.10))
	u.attack_range = 160.0
	u.detect_range = 200.0
	tv._factions._apply_carrier_faction_stats(u)
	u.initial_hull = u.hull
	# One PD-curtain charge per mission. Reset implicitly — fresh TUnit per
	# spawn means no save/load coupling needed.
	u.pd_bubble_charges = 1
	tv._factions._populate_weapons(u)
	tv._units[u.id] = u
	tv._factions._faction_spawned(u)
	tv._carrier_id = u.id
	tv._carrier_ids[u.owner_peer_id] = u.id


func _spawn_wings() -> void:
	# Persistent: if player wings already exist (sector reload), keep them — they
	# carry hull / ordnance / dock state across the jump. _reset_carrier_for_arrival
	# re-forms airborne craft around the carrier.
	for existing: TV.TUnit in tv._units.values():
		if existing.team == 0 and existing.is_wing:
			return
	var carrier: TV.TUnit = tv._units[tv._carrier_id]
	# Reset per-mission WingData flags. Iron Gut (rank-5 pilot perk) is one
	# use per mission — not persisted, cleared on every mission spawn.
	for wd_reset: WingData in GameManager.wings:
		wd_reset.mission_iron_gut_used = false
	var deploy  := GameManager.deployed_wing_indices
	var reserve := GameManager.reserve_wing_indices
	# Fall back to all operational wings if loadout was never set
	if deploy.is_empty() and reserve.is_empty():
		for i in GameManager.wings.size():
			if (GameManager.wings[i] as WingData).is_operational():
				deploy.append(i)
	var all_indices: Array = []
	for i: int in deploy:  all_indices.append([i, false])
	for i: int in reserve: all_indices.append([i, true])
	var slot := 0
	for entry in all_indices:
		var i: int      = entry[0]
		var start_docked: bool = entry[1]
		var wdata: WingData = GameManager.wings[i]
		if not wdata.is_operational():
			continue
		var type_key: String = WingData.WingType.keys()[wdata.wing_type]
		var stats: Array = tv._factions._wing_stats(type_key, wdata.faction)

		# Mint one TUnit per surviving craft on the wing roster (small-craft
		# wings fly as flights of N; capitals are single hulls). Per-craft
		# attack_power = stats[1] / max_craft preserves total wing DPS — a
		# full 5-craft small wing matches today's damage; losses thin DPS
		# linearly. Each craft has its own hull, ordnance, weapons[] copy
		# and pilot perks — perks are wing-level so every craft inherits.
		var craft_n: int = maxi(1, wdata.craft_count)
		for ci in craft_n:
			var u := _spawn_player_craft(wdata, i, type_key, stats, ci, slot,
				all_indices.size(), carrier, start_docked)
			tv._units[u.id] = u
			tv._wing_flights._register_wing_craft(u)
		slot += 1


func _spawn_player_craft(wdata: WingData, wing_idx: int, type_key: String,
		stats: Array, craft_idx: int, slot: int, total_slots: int,
		carrier: TV.TUnit, start_docked: bool) -> TV.TUnit:
	var u := TV.TUnit.new()
	u.id = tv._next_id; tv._next_id += 1
	# Side / ownership come from the parent carrier, so one spawn path serves the
	# local fleet, a teammate's and a PvP opponent's identically (Agent #5).
	u.team = carrier.team
	# A wing flies its own faction's hull (stamped on WingData when it was built
	# or bought) — the armory slots on the WingData index this hardpoint list.
	tv._factions._stamp_faction(u, wdata.faction)
	u.owner_peer_id = carrier.owner_peer_id
	u.ai_controlled = false
	u.parent_id = carrier.id
	u.unit_type = type_key
	u.is_wing = true
	u.roster_idx = wing_idx
	u.wing_idx = wing_idx + tv._peer_wing_offset(u.owner_peer_id)
	u.craft_idx = craft_idx
	u.order = TV.WingOrder.ESCORT
	u.docked = start_docked
	# Spread followers around the leader's spawn point so the formation
	# starts coherent. Per-craft slot offset pulled from _FORMATION_V.
	# Deterministic (Agent #5): the along-axis jitter used to be a bare
	# randf_range, which gives every client a different starting formation and
	# desyncs the match on tick 1. Keyed on the stable (peer, wing, craft) tuple
	# rather than the sim tick, so it also survives a sector reload unchanged.
	var slot_y: float = (float(slot) - float(total_slots) * 0.5) * 70.0
	var foff: Vector2 = tv._formation_offset(craft_idx)
	var jitter: float = TV.SimRand.randf_range_key(
		TV.SimRand.mix([TV._SALT_SPAWN_SCATTER, u.owner_peer_id, u.wing_idx, craft_idx]),
		-60.0, -20.0)
	# Mirror the stand-off behind the carrier for a team-1 deployment, which
	# faces the other way — otherwise the fleet spawns ahead of its own prow.
	var behind: float = jitter if carrier.team == 0 else -jitter
	u.position = carrier.position + Vector2(behind + foff.x, slot_y + foff.y)
	u.facing = carrier.facing
	u.hull = 1.0
	u.initial_hull = 1.0
	u.speed = stats[0]
	# Per-craft attack_power = stats[1] / max_craft so a full small-craft
	# wing of N delivers stats[1] in aggregate (matches the pre-refactor
	# single-unit damage). Capitals (max_craft == 1) are unaffected.
	u.attack_power = stats[1] / float(maxi(wdata.max_craft, 1))
	u.defense = stats[2]
	u.attack_range = stats[3]
	u.accel = stats[4]
	u.turn_rate = stats[5]
	u.detect_range = stats[6]
	# Ability charges live on the wing leader only — hotkey routing resolves
	# through _selected_wing_leader so followers don't need their own counters.
	# Without this restriction, leader-promotion on death would hand the new
	# leader a fresh untouched charge and let the wing fire its signature
	# ability twice per sortie. Followers init to 0; charges stay with the
	# original leader (and are gone with it if it dies).
	tv._wing_flights._init_ability_charges(u, type_key)
	var ord: Array = TV.FactionHulls.ordnance(u.faction, type_key)
	u.missiles   = ord[0]; u.max_missiles   = ord[0]
	u.ammo       = ord[1]; u.max_ammo       = ord[1]
	u.torpedoes  = ord[2]; u.max_torpedoes  = ord[2]
	tv._factions._populate_weapons(u)
	tv._factions._apply_wing_mods(u)
	if wdata.is_capital():
		tv._factions._apply_capital_perks(u, wdata)
	else:
		tv._factions._apply_wing_perks(u)
	tv._factions._faction_spawned(u)
	return u


# Launch every ready player-commanded wing owned by commander `pid`. The
# notification (and its cooldown) is local feedback for the local commander only.
func _scramble_ready_wings(pid: int) -> void:
	var launched := 0
	for unit: TV.TUnit in tv._units.values():
		if unit.is_wing and not unit.ai_controlled and unit.owner_peer_id == pid \
				and unit.docked and unit.hull > 0.0 and unit.dock_timer <= 0.0:
			_launch_wing(unit)
			launched += 1
	if launched > 0 and pid == GameManager.local_peer_id and tv._scramble_cooldown <= 0.0:
		tv._notif("CARRIER UNDER ATTACK — SCRAMBLE", 3.0)
		tv._scramble_cooldown = 8.0


func _launch_wing(wing: TV.TUnit) -> void:
	if wing.dock_timer > 0.0:
		return   # still rearming
	# Multi-craft wings: every live craft must be back at the carrier and
	# rearmed before the wing can relaunch as a flight.
	if not tv._wing_flights._wing_all_ready_to_launch(wing.wing_idx, wing.team):
		return
	# Launch from the wing's OWN carrier (Agent #5) — in multiplayer a teammate's
	# bomber must not relaunch off your deck. Single-player resolves to the one
	# carrier, unchanged.
	var carrier: TV.TUnit = tv._carrier_for(wing)
	if carrier == null or carrier.hull <= 0.0:
		return
	# Wings fly as flights of N — relaunch every live, docked craft of the
	# wing simultaneously. Single-craft (capital) wings collapse to a one-
	# iteration loop. Each craft re-acquires its formation slot relative to
	# the leader; followers spawn at slot offsets so the flight launches as
	# a coherent formation.
	var craft: Array = []
	for u: TV.TUnit in tv._units.values():
		if u.team == wing.team and u.is_wing and u.wing_idx == wing.wing_idx \
				and u.hull > 0.0 and u.docked:
			craft.append(u)
	# Sort so leader (lowest craft_idx) launches first — simplifies later
	# leader-promotion since craft_idx == 0 lives at index 0 of the array.
	craft.sort_custom(func(a: TV.TUnit, b: TV.TUnit) -> bool: return a.craft_idx < b.craft_idx)
	for c: TV.TUnit in craft:
		var foff: Vector2 = tv._formation_offset(c.craft_idx)
		c.docked   = false
		# Deterministic launch scatter (Agent #5) — keyed on the sim tick of the
		# launch plus the craft id, both already synchronized.
		var lk: int = TV.SimRand.mix([TV._SALT_SPAWN_SCATTER, tv._sim_tick, c.id])
		var lj: float = TV.SimRand.randf_range_key(lk, -80.0, -20.0)
		c.position = carrier.position + Vector2(
			(lj if carrier.team == 0 else -lj) + foff.x,
			TV.SimRand.randf_range_key(TV.SimRand.mix([lk, 1]), -50.0, 50.0) + foff.y
		)
		c.facing   = carrier.facing
		c.velocity = Vector2.ZERO
		c.order    = TV.WingOrder.ESCORT
		c.strike_target_id = -1
		# Defensive: a docked craft should already be at full hull (reserves
		# spawn at 1.0; RTB dock heals linearly to 1.0). Guarantee it
		# explicitly so a float drift can't launch a damaged craft.
		c.hull = 1.0
		c.missiles  = c.max_missiles
		c.ammo      = c.max_ammo
		c.torpedoes = c.max_torpedoes
		# Bomber bombing-run state — clear so the new sortie starts in APPROACH.
		c.bomber_run_phase    = 0
		c.bomber_egress_until = -1.0
		c.bomber_egress_dir   = Vector2.ZERO
		# HF Dive Strike state — clear extend / armed flags so the next sortie
		# can commit its dive cleanly.
		c.hf_dive_armed = false
		c.extend_until  = -1.0
		c.extend_dir    = Vector2.ZERO
		# Fighter Split-S state — drop any active boost / lingering charge stamp
		# from the previous sortie. turn_rate is restored from the WING_STATS
		# baseline below (already happens implicitly because c.turn_rate is set
		# to the type's stats earlier in the spawn path; this clears the latch).
		if c.splits_until > 0.0:
			c.splits_until = -1.0
			c.speed_mul = 1.0
			c.turn_rate = c.turn_rate / Balance.FIGHTER_SPLITS_TURN_MUL
		c.fighter_tail_timer = 0.0
		tv._factions._reset_weapon_cooldowns(c)
	print("[Tactical] Wing %s launched from hangar (%d craft)." % [wing.unit_type, craft.size()])


func _spawn_enemy_fleet(fleet: Dictionary) -> void:
	# STRIKE / CARRIER_STRIKE: enemy formation actively closes on the player
	# instead of orbiting its spawn point. Carriers (speed 0) stay anchored
	# because the speed-zero early-return in _move_enemy short-circuits the
	# ai_state machine — only their escort screen advances. Sets the same
	# is_aggressive flag BATTLE / RELIEVE use, so units re-engage after each
	# kill instead of falling back to patrol.
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(tv._mission.target_sector_idx if tv._mission else 42))
	# Anchor (Hybrid pull-left rework). CARRIER_STRIKE keeps the deep far-edge
	# anchor (the carrier is the prize, it's a push into enemy depth). STRIKE pulls
	# left so (a) the approach cruise is ~10.9k px not ~16.7k, and (b) there's real
	# room between the spawn and the far-edge escape line for a catchable chase —
	# WITHDRAWING starts mid-map (it's already breaking contact), ADVANCE/REPAIRING
	# anchor a bit deeper. Without this, the escape line sat ~1.4k px from spawn and
	# any runner cleared it before the player (16.7k px away) could intercept.
	var cx := TV.WORLD_W - 1700.0
	if tv._mission and tv._mission.mission_type == MissionData.MissionType.STRIKE:
		cx = TV.WORLD_W * 0.50 if tv._mission.archetype == 2 else TV.WORLD_W * 0.62
	var cy := TV.WORLD_H * 0.5
	var primary_set := false

	# Legacy column layout: every class spread at a constant 200 px (the old loop
	# ignored its 4th column). _lay_fleet_line takes the spread per entry, so all
	# five rows pass 200 — preserving the original silhouette exactly.
	var spawned := tv._mission_spawns._lay_fleet_line(fleet, "enemy", [
		["carriers",         cx + 150.0, cy, 200.0],
		["support_carriers", cx +  75.0, cy, 200.0],
		["cruisers",         cx,         cy, 200.0],
		["destroyers",       cx - 300.0, cy, 200.0],
		["frigates",         cx - 550.0, cy, 200.0],
	], rng)
	for u: TV.TUnit in spawned:
		_make_aggressive(u)
		if not primary_set:
			u.is_primary_target = true
			tv._primary_id = u.id
			primary_set = true

	# Guaranteed primary target fallback
	if not primary_set:
		var u := _new_enemy("cruiser", Vector2(cx, cy), rng)
		_make_aggressive(u)
		u.is_primary_target = true
		tv._primary_id = u.id

	# STRIKE-only posture pass — applies the MissionData.archetype roll to the
	# primary target. Gated by mission_type so CARRIER_STRIKE (which shares this
	# spawn helper) is unaffected. Posture state is stamped on the primary TUnit
	# and read by _move_enemy / _capital_ai_step. See docs/mission-types.md
	# § Mission Types #5.
	if tv._mission and tv._mission.mission_type == MissionData.MissionType.STRIKE \
			and tv._primary_id in tv._units:
		_apply_strike_posture(tv._units[tv._primary_id])


func _apply_strike_posture(primary: TV.TUnit) -> void:
	# Far-edge jump-out point for WITHDRAWING / escape-threshold runners.
	primary.strike_jump_out = Vector2(TV.WORLD_W - Balance.STRIKE_JUMP_OUT_X, primary.position.y)
	primary.strike_posture  = tv._mission.archetype
	match tv._mission.archetype:
		1:
			# REPAIRING — primary anchored at spawn (speed=0 → _capital_ai_step's
			# speed-zero branch keeps it stationary while still facing threats).
			# Self-repair is DEFERRED to first contact (strike_repair_armed): on the
			# 8x map the long approach would otherwise heal it to full before you
			# arrive, inverting the "strike before repairs complete" fiction. Escorts
			# orbit close because they spawn close to the anchored primary.
			primary.speed = 0.0
			primary.strike_repair_armed = true
		2:
			# WITHDRAWING — armed but holding. It does NOT bolt at spawn (that made
			# it an auto-escape on the 8x map). It waits until a player unit closes
			# within STRIKE_CONTACT_RADIUS, then latches the run (see _check_mission).
			primary.strike_armed_runner = true
		_:
			# ADVANCE — default; _make_aggressive already set ai_state to
			# "advance". Nothing extra to do.
			pass


func _make_aggressive(u: TV.TUnit) -> void:
	# Flip a freshly-spawned enemy into close-the-distance mode. Units in
	# "advance" steer toward the nearest team-0 unit (no range cap) and
	# re-enter "advance" after losing a target instead of falling back to
	# patrol — keeps the enemy formation pressing across the whole mission.
	u.ai_state = "advance"
	u.is_aggressive = true


func _new_enemy(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TV.TUnit:
	var side_f: int = tv._factions._side_faction(1)
	var stats: Array = tv._factions._npc_stats(type, side_f)
	var u := TV.TUnit.new()
	u.id = tv._next_id; tv._next_id += 1
	u.team = 1
	tv._factions._stamp_faction(u, side_f)
	u.unit_type = type
	u.position = pos
	u.facing = PI
	u.hull = 1.0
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
	u.ai_state = "patrol"
	tv._factions._populate_weapons(u)
	# Capital ships fight at their longest-weapon envelope, not at the single
	# average-gun scalar in ENEMY_STATS — without this, cruisers/destroyers
	# brawl at average gun range and waste their long-gun reach. Cap at the
	# best-ranged hardpoint; small craft enemies (none today, but future-proof)
	# leave the ENEMY_STATS scalar alone.
	var longest_weapon_range: float = _max_weapon_range(u)
	if longest_weapon_range > u.attack_range:
		u.attack_range = longest_weapon_range
	tv._units[u.id] = u
	tv._factions._faction_spawned(u)
	# Carrier-class enemies populate their hangar with docked small-craft wings.
	if Balance.ENEMY_HANGAR_COMPOSITION.has(type):
		_spawn_enemy_hangar(u, rng)
	return u


# Returns the longest range across all hardpoints, or 0 if the unit has none.
# Used to keep capital AI's attack_range honest (longest gun, not average).
func _max_weapon_range(u: TV.TUnit) -> float:
	var r: float = 0.0
	for w in u.weapons:
		r = maxf(r, float(w.get("range", 0.0)))
	return r


# Populate the parent's hangar with docked wings, mirroring the player loadout
# spawn shape: TUnit per wing, team=1, is_wing=true, parent_id=parent.id.
# Stats / weapons / ordnance pull from the same WING_STATS / Weapons.WEAPONS_TABLE /
# Weapons.WING_ORDNANCE used by player wings — enemies just fly the same airframes
# in danger-red.
func _spawn_enemy_hangar(parent: TV.TUnit, rng: RandomNumberGenerator) -> void:
	var roster: Array = Balance.ENEMY_HANGAR_COMPOSITION.get(parent.unit_type, [])
	var slot := 0
	for entry in roster:
		# A faction that lacks the airframe launches its substitute, or nothing
		# (FactionHulls.SUBSTITUTES). A skipped entry mints no wing and draws no rng.
		var type_key: String = TV.FactionHulls.substitute_role(parent.faction, String(entry[0]))
		if type_key == "":
			continue
		var count: int       = int(entry[1])
		for _i in count:
			# Each roster entry mints one wing — a flight of 5 small craft
			# sharing wing_idx, parent_id, and dock cadence.
			var leader := _new_enemy_wing(type_key, parent, slot, rng)
			leader.dock_timer = float(slot) * 0.4
			slot += 1


# Mint a 5-craft enemy wing (small-craft only — there are no enemy capital
# "wings"; capital ships are minted directly by _spawn_enemy_fleet). Returns
# the leader (craft_idx == 0). Followers spawn at formation slots and share
# wing_idx, parent_id, and tier-scaled perks.
func _new_enemy_wing(type_key: String, parent: TV.TUnit, slot: int,
		rng: RandomNumberGenerator) -> TV.TUnit:
	var stats: Array = tv._factions._wing_stats(type_key, parent.faction)
	var craft_n: int = 5   # all enemy small-craft wings fly as flights of 5
	var ord: Array = TV.FactionHulls.ordnance(parent.faction, type_key)
	var max_craft_f: float = float(maxi(craft_n, 1))
	var formation_id: int = tv._enemy_next_wing_idx
	tv._enemy_next_wing_idx -= 1
	# Roll perks once per wing so all craft of the wing share the same perk
	# loadout (mirrors the player wing model, where perks come from the pilot).
	# The template needs is_wing/team/unit_type/weapons set for the perk fn's
	# eligibility checks (has_missile pool gate, airframe filter).
	var perk_template := TV.TUnit.new()
	perk_template.is_wing   = true
	perk_template.team      = 1
	perk_template.unit_type = type_key
	tv._factions._stamp_faction(perk_template, parent.faction)
	tv._factions._populate_weapons(perk_template)
	tv._factions._apply_enemy_wing_perks(perk_template, rng)

	var leader: TV.TUnit = null
	for ci in craft_n:
		var u := TV.TUnit.new()
		u.id = tv._next_id; tv._next_id += 1
		u.team = 1
		tv._factions._stamp_faction(u, parent.faction)
		u.unit_type = type_key
		u.is_wing = true
		u.wing_idx = formation_id
		u.craft_idx = ci
		u.parent_id = parent.id
		u.docked = true
		var foff: Vector2 = tv._formation_offset(ci)
		u.position = parent.position + Vector2(
			rng.randf_range(-30.0, 30.0) + foff.x,
			(float(slot) - 2.5) * 18.0 + foff.y
		)
		u.facing = parent.facing
		u.hull = 1.0
		u.initial_hull = 1.0
		u.speed = stats[0]
		# Per-craft attack_power preserves total wing DPS — five craft × 1/5
		# match the existing single-blip damage budget. ENEMY_WING_ATK_MUL is
		# the parity knockdown vs same-airframe player wings.
		u.attack_power = stats[1] * Balance.ENEMY_WING_ATK_MUL / max_craft_f
		u.defense = stats[2] * Balance.ENEMY_WING_DEF_MUL
		u.attack_range = stats[3]
		u.accel = stats[4]
		u.turn_rate = stats[5]
		u.detect_range = stats[6]
		# Leader-only charge init (see _init_ability_charges). Followers carry 0
		# so a death-driven leader promotion can't mint a second ability use.
		# HF still needs the speed_mul / dive_until reset on every craft so the
		# Dive Boost effect fans out cleanly via _move_follower.
		if type_key == "HEAVY_FIGHTER":
			u.speed_mul = 1.0
			u.dive_until = -1.0
		elif type_key == "RECON":
			u.cloak_until   = -1.0
		tv._wing_flights._init_ability_charges(u, type_key)
		u.missiles  = ord[0]; u.max_missiles  = ord[0]
		u.ammo      = ord[1]; u.max_ammo      = ord[1]
		u.torpedoes = ord[2]; u.max_torpedoes = ord[2]
		tv._factions._populate_weapons(u)
		# Copy the rolled perk flags from the template — every craft of the
		# wing carries the same passive perks at spawn.
		u.perk_ace_pilot     = perk_template.perk_ace_pilot
		u.perk_dead_eye      = perk_template.perk_dead_eye
		u.perk_turn_fighter  = perk_template.perk_turn_fighter
		u.perk_hunter        = perk_template.perk_hunter
		u.perk_veteran       = perk_template.perk_veteran
		u.cannon_hit_bonus   = perk_template.cannon_hit_bonus
		# Override the default reactive-ability charges with the tier-scaled
		# grant on the template. Enemy wings don't get the player baseline of
		# "1 charge per sortie"; charges only exist when supply tier rolls
		# them in `_apply_enemy_wing_perks`. Leader-only — followers inherit 0.
		if ci == 0:
			u.splits_charges = perk_template.splits_charges
			u.dive_charges   = perk_template.dive_charges
		# Re-apply turn_fighter's airframe bonus (perks bake stat tweaks per
		# unit; copying the flag isn't enough for the +25% turn_rate).
		if u.perk_turn_fighter:
			u.turn_rate *= 1.25
		tv._units[u.id] = u
		tv._wing_flights._register_wing_craft(u)
		tv._factions._faction_spawned(u)
		if ci == 0:
			leader = u
	return leader
