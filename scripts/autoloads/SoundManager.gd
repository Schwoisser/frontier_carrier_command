extends Node

# =============================================================================
#  SoundManager — procedural beep / tone generator via AudioStreamGenerator.
#  All sounds are synthesised at runtime — no audio files required.
#
#  Usage:  SoundManager.ui_click()
#          SoundManager.success()
#          etc.
# =============================================================================

const MIX_RATE := 44100.0

# ---------------------------------------------------------------------------
# Note queue — each entry: {freq1, freq2, amp, duration}
# ---------------------------------------------------------------------------
var _queue: Array = []

# Active note state (flat vars, avoids Dictionary mutation issues)
var _active    := false
var _freq1     := 440.0
var _freq2     := 440.0
var _amp       := 0.20
var _pos       := 0
var _total     := 0
var _phase     := 0.0

var _player:   AudioStreamPlayer = null
var _playback: AudioStreamGeneratorPlayback = null

# While true every preset is dropped at the queue. Set by SectorSimDriver around
# a HIDDEN TacticalView instance (a live sector the local player is not looking
# at) so its combat / notif / jump sounds stay silent. Feedback-only — nothing in
# the sim reads it.
var muted: bool = false


func _ready() -> void:
	var gen := AudioStreamGenerator.new()
	gen.mix_rate     = MIX_RATE
	gen.buffer_length = 0.05          # 50 ms — low latency

	_player = AudioStreamPlayer.new()
	_player.stream    = gen
	_player.volume_db = -8.0
	add_child(_player)
	_player.play()
	_playback = _player.get_stream_playback()


func _process(_delta: float) -> void:
	if _playback == null:
		return
	var n := _playback.get_frames_available()
	if n <= 0:
		return
	var buf := PackedVector2Array()
	buf.resize(n)
	for i in n:
		var s := _next_sample()
		buf[i] = Vector2(s, s)
	_playback.push_buffer(buf)


# ---------------------------------------------------------------------------
# Internal sample generator
# ---------------------------------------------------------------------------

func _next_sample() -> float:
	# Start next queued note if idle
	if not _active:
		if _queue.is_empty():
			return 0.0
		var note: Dictionary = _queue.pop_front()
		_freq1  = note.get("freq1",    440.0)
		_freq2  = note.get("freq2",    _freq1)
		_amp    = note.get("amp",      0.20)
		_total  = int(note.get("duration", 0.1) * MIX_RATE)
		_pos    = 0
		_phase  = 0.0
		_active = true

	if _pos >= _total:
		_active = false
		return 0.0

	# Amplitude envelope  (5% attack, 20% release, flat sustain in between)
	var t   := float(_pos) / float(_total)
	var env := 1.0
	if t < 0.05:
		env = t / 0.05
	elif t > 0.80:
		env = (1.0 - t) / 0.20

	var freq: float = lerp(_freq1, _freq2, t)
	var s    := sin(_phase) * _amp * env
	_phase    = fmod(_phase + TAU * freq / MIX_RATE, TAU * 8.0)
	_pos     += 1
	return s


# ---------------------------------------------------------------------------
# Internal helper
# ---------------------------------------------------------------------------

func _note(f1: float, f2: float, dur: float, amp: float = 0.20) -> void:
	if muted:
		return
	_queue.append({"freq1": f1, "freq2": f2, "amp": amp, "duration": dur})


# ---------------------------------------------------------------------------
# Sound presets
# ---------------------------------------------------------------------------

func ui_click() -> void:
	_note(660.0, 660.0, 0.04, 0.18)


func wing_order() -> void:
	_note(880.0, 880.0, 0.05, 0.15)


func combat_hit() -> void:
	# Short downward sweep — dull impact
	_note(200.0, 80.0, 0.07, 0.24)


func success() -> void:
	# Ascending three-note chime
	_note(523.0, 523.0, 0.10, 0.20)
	_note(659.0, 659.0, 0.10, 0.20)
	_note(784.0, 784.0, 0.18, 0.26)


func failure() -> void:
	# Descending three-note tone
	_note(392.0, 392.0, 0.12, 0.20)
	_note(330.0, 330.0, 0.12, 0.20)
	_note(262.0, 262.0, 0.22, 0.26)


func wave_alarm() -> void:
	# Two-tone repeating alert
	_note(440.0, 440.0, 0.13, 0.20)
	_note(330.0, 330.0, 0.13, 0.20)
	_note(440.0, 440.0, 0.13, 0.20)
	_note(330.0, 330.0, 0.13, 0.20)


func scan_complete() -> void:
	# Rising sweep
	_note(880.0, 1047.0, 0.22, 0.20)


func jump_tone() -> void:
	# Long rising sweep — jump travel sound
	_note(110.0, 1400.0, 1.80, 0.26)
