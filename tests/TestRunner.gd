extends Node

# =============================================================================
#  TestRunner — runs all unit tests and prints a summary.
#
#  Usage: Add a scene with this script attached and run it in Godot.
#         Results appear in the Output panel.
#         Returns exit code 1 on any failure (useful for CI).
# =============================================================================


const TEST_SAVE_PATH := "user://test_save.json"

# Asset imports live in the gitignored `.godot/`, so a fresh clone — or a pull
# that adds art — has the PNGs and their `.import` files but no imported
# textures. `ResourceLoader.exists()` still answers true (it reads the
# `.import`), `load()` returns null, and seven suites go red with "Failed
# loading resource" noise instead of a real result. Probe one texture per
# family up front and say what to run, so a cold checkout reports the cause
# rather than 100+ bogus failures. `tests/run_tests.sh` does the import for you.
const _IMPORT_ROOT := "res://assets"
const _IMPORT_HINT := "!! ASSET IMPORTS ARE STALE — run `tests/run_tests.sh` (or `godot --headless --import --path .`) first.\n!! Sprite, backdrop and TacticalView-instancing suites will fail for that reason alone."


# False when a delivered asset exists on disk but will not load. An asset that
# is genuinely absent is not an import problem — the suites cover that case
# themselves (a missing sprite falls back to the procedural blip).
#
# One probe per directory, discovered by walking res://assets rather than from
# a hand-listed set: the motivating case is "a pull adds art", and newly added
# art lands in a directory a fixed list does not name, while the old probe
# (federation/carrier.png, imported on a previous run) loads fine and reports
# ready. A list cannot track directories it does not know about.
func _imports_ready() -> bool:
	for path: String in _probe_paths(_IMPORT_ROOT):
		if load(path) == null:
			return false
	return true


# The first .png in every directory under `root`, recursively.
func _probe_paths(root: String) -> Array:
	var out: Array = []
	var d := DirAccess.open(root)
	if d == null:
		return out
	var picked := false
	d.list_dir_begin()
	var name := d.get_next()
	var subdirs: Array = []
	while name != "":
		if d.current_is_dir():
			if not name.begins_with("."):
				subdirs.append(root.path_join(name))
		elif not picked and name.to_lower().ends_with(".png"):
			var p: String = root.path_join(name)
			if ResourceLoader.exists(p):
				out.append(p)
				picked = true
		name = d.get_next()
	d.list_dir_end()
	for sub: String in subdirs:
		out.append_array(_probe_paths(sub))
	return out


func _ready() -> void:
	# Redirect every save/load/delete in the run to a throwaway file so the
	# player's real campaign save (SaveManager.SAVE_PATH) is never touched.
	SaveManager.save_path = TEST_SAVE_PATH
	var suites: Array = [
		load("res://tests/unit/TestSectorData.gd").new(),
		load("res://tests/unit/TestPilotData.gd").new(),
		load("res://tests/unit/TestWingData.gd").new(),
		load("res://tests/unit/TestWarStateManager.gd").new(),
		load("res://tests/unit/TestMissionGenerator.gd").new(),
		load("res://tests/unit/TestSectorMapGenerator.gd").new(),
		load("res://tests/unit/TestSaveManager.gd").new(),
		load("res://tests/unit/TestGameManager.gd").new(),
		load("res://tests/unit/TestUpgradeScreen.gd").new(),
		load("res://tests/unit/TestFogOfWar.gd").new(),
		load("res://tests/unit/TestOrdnance.gd").new(),
		load("res://tests/unit/TestLoadout.gd").new(),
		load("res://tests/unit/TestRearm.gd").new(),
		load("res://tests/unit/TestCombatPause.gd").new(),
		load("res://tests/unit/TestNewFeatures.gd").new(),
		load("res://tests/unit/TestDebriefScreen.gd").new(),
		load("res://tests/unit/TestWeapons.gd").new(),
		load("res://tests/unit/TestUnitFactory.gd").new(),
		load("res://tests/unit/TestPhysics.gd").new(),
		load("res://tests/unit/TestWingCombat.gd").new(),
		load("res://tests/unit/TestEnemyAI.gd").new(),
		load("res://tests/unit/TestMissionSpawn.gd").new(),
		load("res://tests/unit/TestMissionResolve.gd").new(),
		load("res://tests/unit/TestTacticalHud.gd").new(),
		load("res://tests/unit/TestConventions.gd").new(),
		load("res://tests/unit/TestCampaignProduction.gd").new(),
		load("res://tests/unit/TestEnemyHangar.gd").new(),
		load("res://tests/unit/TestLockstepEngine.gd").new(),
		load("res://tests/unit/TestAbstractCombat.gd").new(),
		load("res://tests/unit/TestBotCommander.gd").new(),
		load("res://tests/unit/TestMigrationEvents.gd").new(),
		load("res://tests/unit/TestMatchSetup.gd").new(),
		load("res://tests/unit/TestStrategicConductor.gd").new(),
		load("res://tests/unit/TestTacticalBotController.gd").new(),
		load("res://tests/unit/TestDeterminism.gd").new(),
		load("res://tests/unit/TestMultiplayerSim.gd").new(),
		load("res://tests/unit/TestCampaignBattle.gd").new(),
		load("res://tests/unit/TestInsysJump.gd").new(),
		load("res://tests/unit/TestCampaignCommands.gd").new(),
		load("res://tests/unit/TestSectorSimDriver.gd").new(),
		load("res://tests/unit/TestSectorTransitions.gd").new(),
		load("res://tests/unit/TestMissionOwnership.gd").new(),
		load("res://tests/unit/TestCampaignMatch.gd").new(),
		load("res://tests/unit/TestFactionChoice.gd").new(),
		load("res://tests/unit/TestFactions.gd").new(),
		load("res://tests/unit/TestFactionCaveCats.gd").new(),
		load("res://tests/unit/TestFactionLyceum.gd").new(),
		load("res://tests/unit/TestFactionLitany.gd").new(),
		load("res://tests/unit/TestShipSprites.gd").new(),
		load("res://tests/unit/TestHudGlyphs.gd").new(),
		load("res://tests/unit/TestSpaceBackdrop.gd").new(),
		load("res://tests/unit/TestArmory.gd").new(),
		load("res://tests/unit/TestTacticalPalette.gd").new(),
		load("res://tests/unit/TestStaticDraw.gd").new(),
	]

	# Suites that instantiate a scene (the replay-determinism harness) need to
	# add_child onto the live tree; doing that from inside _ready fails with
	# "parent node is busy setting up children". One frame of slack fixes it.
	await get_tree().process_frame

	var imports_ok: bool = _imports_ready()

	print("\n========== FRONTIER CARRIER COMMAND — TEST RUN ==========")
	if not imports_ok:
		print(_IMPORT_HINT)
	var total_fail := 0
	for suite in suites:
		suite.run()
		var report: String = suite.report()
		print(report)
		if suite.failed():
			total_fail += 1

	print("==========================================================")
	if total_fail == 0:
		print("ALL SUITES PASSED")
	else:
		print("%d SUITE(S) FAILED" % total_fail)
		if not imports_ok:
			print(_IMPORT_HINT)
	print("==========================================================\n")

	SaveManager.delete_save()
	get_tree().quit(1 if total_fail > 0 else 0)
