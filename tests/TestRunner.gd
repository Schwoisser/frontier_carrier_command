extends Node

# =============================================================================
#  TestRunner — runs all unit tests and prints a summary.
#
#  Usage: Add a scene with this script attached and run it in Godot.
#         Results appear in the Output panel.
#         Returns exit code 1 on any failure (useful for CI).
# =============================================================================


func _ready() -> void:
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
		load("res://tests/unit/TestPhysics.gd").new(),
		load("res://tests/unit/TestCampaignProduction.gd").new(),
		load("res://tests/unit/TestEnemyHangar.gd").new(),
		load("res://tests/unit/TestLockstepEngine.gd").new(),
		load("res://tests/unit/TestAbstractCombat.gd").new(),
		load("res://tests/unit/TestBotCommander.gd").new(),
		load("res://tests/unit/TestMigrationEvents.gd").new(),
		load("res://tests/unit/TestMatchSetup.gd").new(),
		load("res://tests/unit/TestMultiCarrierBattle.gd").new(),
		load("res://tests/unit/TestStrategicConductor.gd").new(),
		load("res://tests/unit/TestTacticalBotController.gd").new(),
		load("res://tests/unit/TestCarrierJump.gd").new(),
	]

	print("\n========== FRONTIER CARRIER COMMAND — TEST RUN ==========")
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
	print("==========================================================\n")

	get_tree().quit(1 if total_fail > 0 else 0)
