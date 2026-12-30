#!/usr/bin/env python
"""Floating chat-style pill for the live conversation written by live_transcribe.py and Speak-InPill.ps1.

Cards, newest at the bottom: your speech (green, right), Copilot's speech (blue, left), and a dim card for the
sentence you are saying right now. Never takes keyboard focus, semi-transparent; always on top unless unpinned, with a taskbar
button that brings it forward.
The cards are drawn directly on one canvas (not as one window per card), so scrolling and adding cards do not flicker.
  - Drag with the left mouse button to move it.
  - Right-click: Copy text, Mute or unmute the microphone and the speaker, Clear view (hides the cards shown so far; the files keep them), Always on top, Close live chat.
Reads status.json, user_turns.jsonl, assistant_turns.jsonl and live.txt from the same folder (or --dir).
"""
import argparse
import ctypes
import json
import os
import subprocess
import sys
import time
import tkinter as tk
import tkinter.font as tkfont
import traceback
from datetime import datetime, timezone

sys.path.append(os.path.dirname(os.path.abspath(__file__)))  # the tests load this file from elsewhere
import live_chat_settings
import live_chat_taskbar

BG = "#1b1f2a"  # BG to LIVE_CARD: the palette of the current theme, set by apply_palette
FG = "#f2f4f8"
MUTED = "#8b93a7"
SURFACE = "#2d3446"
EDGE = "#46506a"
GREEN = "#3ddc84"
AMBER = "#ffb020"
RED = "#ff5a5f"
BLUE = "#4da3ff"
PURPLE = "#b48cff"  # Working: a long task is running after a progress update
USER_CARD, USER_TEXT = "#21402d", "#d9f7e1"
BOT_CARD, BOT_TEXT = "#1f3856", "#dcecff"
WORK_CARD, WORK_TEXT = "#35265a", "#e6d9ff"  # the Working card
LIVE_CARD = "#1b2f24"
BUTTON_FILL = "#2a3350"
DEFAULT_WIDTH = 640
MIN_WIDTH, MAX_WIDTH = 380, 1300
DEFAULT_CARDS_MAX = 520   # height of the card area before it scrolls; changed by the resize grip
MIN_CARDS, MAX_CARDS = 120, 900
MAX_HEIGHT = 720
MAX_CARD_CHARS = 3000
MAX_TURNS = 1000
TAG_TOP, BODY_BOTTOM = 6, 7
RECOLOUR_OPTIONS = ("bg", "fg", "activebackground", "activeforeground", "selectcolor", "troughcolor", "highlightbackground")
CANCEL_W = 22  # width of the x on a waiting card
COPY_W = 22  # width of the copy icon shown while the mouse is over a card
METER_WIDTH = 64  # the microphone and speaker level bars in the header
METER_HEIGHT = 12


def apply_palette(theme):
	"""Switch the interface colours (the module globals) to those of a theme."""
	global BG, FG, MUTED, SURFACE, EDGE, BUTTON_FILL, LIVE_CARD
	ui = live_chat_settings.THEMES[theme]["ui"]
	BG, FG, MUTED, SURFACE, EDGE, BUTTON_FILL, LIVE_CARD = (ui[key] for key in ("bg", "fg", "muted", "surface", "edge", "button", "live"))


def read_jsonl(path):
	rows = []
	try:
		with open(path, "r", encoding="utf-8") as handle:
			for line in handle:
				try:
					rows.append(json.loads(line))
				except ValueError:
					pass
	except OSError:
		pass
	return rows


def read_json(path):
	try:
		with open(path, "r", encoding="utf-8") as handle:
			return json.load(handle)
	except (OSError, ValueError):
		return {}


def read_text(path):
	try:
		with open(path, "r", encoding="utf-8") as handle:
			return handle.read().strip()
	except OSError:
		return ""


def load_settings(folder):
	return read_json(os.path.join(folder, "pill-settings.json"))


def save_settings(folder, data):
	try:
		with open(os.path.join(folder, "pill-settings.json"), "w", encoding="utf-8") as handle:
			json.dump(data, handle, indent=1)
	except OSError:
		pass


def local_stamp(utc_text):
	"""The card's UTC time as a local datetime, or None."""
	try:
		return datetime.fromisoformat(utc_text.replace("Z", "+00:00")).astimezone()
	except (ValueError, AttributeError):
		return None


def item_order_key(turn):
	if turn.get("role") == "user" and turn.get("turnId"):
		return ("user", turn["turnId"])
	return (turn.get("role", ""), turn.get("utc", ""), turn.get("text", ""), bool(turn.get("progress")), bool(turn.get("_status")))


def item_order_signature(items):
	return tuple(item_order_key(turn) for turn in items)


def order_items_for_display(items, pickup_events, frozen_order=None):
	"""Move picked-up user cards by pickup time without changing their original UTC stamps."""
	pickup_by_turn = {}
	for row in pickup_events:
		if not isinstance(row, dict):
			continue
		turn_id, turn_utc = row.get("turnId"), row.get("turnUtc")
		picked_utc, order = row.get("pickedUpUtc"), row.get("order")
		if not isinstance(turn_id, str) or not turn_id or not isinstance(turn_utc, str) or not turn_utc:
			continue
		if not isinstance(picked_utc, str) or local_stamp(picked_utc) is None:
			continue
		if isinstance(order, bool) or not isinstance(order, int) or order < 1:
			continue
		pickup_by_turn.setdefault(turn_id, row)

	def display_key(index_turn):
		index, turn = index_turn
		if turn.get("_status") and not turn.get("problem"):
			return (2, turn.get("utc", ""), 0, 0, index)
		pickup = pickup_by_turn.get(turn.get("turnId")) if turn.get("role") == "user" and not turn.get("cancelled") else None
		if pickup and pickup["turnUtc"] == turn.get("utc"):
			return (0, pickup["pickedUpUtc"], 1, pickup["order"], index)
		return (0, turn.get("utc", ""), 0, 0, index)

	ordered = [turn for _, turn in sorted(enumerate(items), key=display_key)]
	if frozen_order is None:
		return ordered
	available = {}
	for turn in ordered:
		available.setdefault(item_order_key(turn), []).append(turn)
	kept_ids = set()
	prefix = []
	for key in frozen_order:
		bucket = available.get(key)
		if bucket:
			turn = bucket.pop(0)
			prefix.append(turn)
			kept_ids.add(id(turn))
	return prefix + [turn for turn in ordered if id(turn) not in kept_ids]


def age_seconds(utc_text):
	try:
		moment = datetime.strptime(utc_text, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc)
		return (datetime.now(timezone.utc) - moment).total_seconds()
	except (TypeError, ValueError):
		return 1e9


ACTIVE_LISTENER_STATES = {"starting", "loading-model", "listening", "no-audio"}
LISTENER_PROBLEM_STATES = {"idle-timeout", "duration-limit", "worker-failed", "listener-failed", "setup-problem"}


AGENT_AWAY_SECONDS = 30


def agent_away_text(folder, status, auto_speaking=False):
	"""How long the agent has been out of sight, or None while it is waiting, speaking or was seen recently.
	The files cannot tell a busy agent from one whose turn has ended, so only the time is reported."""
	def file_age(name):
		try:
			return time.time() - os.path.getmtime(os.path.join(folder, name))
		except OSError:
			return None
	waiting = file_age("listening.flag")
	if (waiting is not None and waiting < 4) or (not auto_speaking and file_age("speaker.pid") is not None):
		return None
	started = age_seconds(status.get("startedUtc"))
	seen = file_age("agent-seen.txt")
	if seen is not None and seen <= started:
		if seen <= AGENT_AWAY_SECONDS:
			return None
		amount = "%d s" % seen if seen < 60 else "%d min" % (seen // 60) if seen < 3600 else "%d h" % (seen // 3600)
		return "agent seen %s ago" % amount
	return "agent not seen yet" if AGENT_AWAY_SECONDS < started < 1e9 else None


def listener_failure(status, age):
	state = status.get("state", "no status")
	if state in LISTENER_PROBLEM_STATES:
		return state, status.get("detail") or "The live-chat listener stopped without a reason."
	if state in ACTIVE_LISTENER_STATES and age > 10:
		return "listener-failed", "The listener stopped updating its status; the last update was more than 10 seconds ago."
	return None


def terminal_notice_text(state):
	return {
		"idle-timeout": "Live chat stopped after a long period without recognized speech. The reason is shown in the pill.",
		"duration-limit": "Live chat stopped because its requested runtime limit was reached. The reason is shown in the pill.",
		"worker-failed": "The live-chat speech worker failed. The reason is shown in the pill.",
		"listener-failed": "The live-chat listener stopped responding. The reason is shown in the pill.",
	}.get(state)


def no_activate(window):
	"""Keep the pill from taking focus or showing in the taskbar (Windows only)."""
	try:
		user32 = ctypes.windll.user32
		hwnd = user32.GetParent(window.winfo_id()) or window.winfo_id()
		style = user32.GetWindowLongW(hwnd, -20)
		user32.SetWindowLongW(hwnd, -20, style | 0x08000000 | 0x00000080)  # NOACTIVATE | TOOLWINDOW
	except (AttributeError, OSError):
		pass


class Pill:
	def __init__(self, folder, close_after_stop):
		self.folder = folder
		self.close_after_stop = close_after_stop
		self.closing = False
		self.close_error = None
		saved = load_settings(folder)
		self.always_on_top = saved.get("always_on_top") is not False
		self.pin_tooltip = None
		self.taskbar = None
		self.width = min(max(saved["width"], MIN_WIDTH), MAX_WIDTH) if isinstance(saved.get("width"), int) else DEFAULT_WIDTH
		self.cards_max = min(max(saved["cards_max"], MIN_CARDS), MAX_CARDS) if isinstance(saved.get("cards_max"), int) else DEFAULT_CARDS_MAX
		prefs = live_chat_settings.clean_settings(saved)
		self.font_size = prefs["font_size"]
		self.visible_cards = prefs["visible_cards"]  # cards per page; older ones stay in the files and are reached with the page buttons
		self.pause_seconds = prefs["pause_seconds"]  # None: the listener keeps its own default
		self.default_pause = 2.0  # the default of Start-LiveChat.ps1 -PauseSeconds
		self.theme = prefs["theme"]
		apply_palette(self.theme)
		self.ui = live_chat_settings.THEMES[self.theme]["ui"]
		self.color_overrides = prefs["colors"]  # only the colours the person chose; the others follow the theme
		self.colors = live_chat_settings.theme_colors(self.theme, self.color_overrides)
		self.opacity = prefs["opacity"]
		self.speech_rate = prefs["speech_rate"]
		self.mic_threshold = prefs["mic_threshold"]  # percent; None: the listener keeps its own default
		self.acknowledge = prefs["acknowledge"]
		self.highlight_word = prefs["highlight_word"]
		self.show_time = prefs["show_time"]
		self.font_family = prefs["font_family"]
		self.input_device = prefs["input_device"]  # microphone name; None: the system default
		self.voice = prefs["voice"]  # voice name; None: the Windows default voice
		self.pad_x = prefs["card_padding"]
		self.gap = prefs["card_spacing"]
		self.positions = prefs["positions"]  # window place per arrangement of the monitors
		self.settings_dialog = None
		if self.pause_seconds is not None:
			live_chat_settings.write_pause_file(folder, self.pause_seconds)
		live_chat_settings.write_threshold_file(folder, self.mic_threshold)
		live_chat_settings.write_rate_file(folder, self.speech_rate)
		live_chat_settings.write_acknowledge_flag(folder, self.acknowledge)
		live_chat_settings.write_input_file(folder, self.input_device)
		live_chat_settings.write_voice_file(folder, self.voice)
		self.set_metrics()
		self.fixed_height = bool(saved.get("fixed_height"))  # true once the user has sized the window by hand
		self.voice_volume = min(max(saved["voice_volume"], 0), 100) if isinstance(saved.get("voice_volume"), int) else 100  # volume of the agent's voice, set with the speaker bar
		self.collapsed = False
		self.hidden_before = ""  # "Clear view": cards up to this time are not shown, until the pill is closed; the files keep them
		self.seen_turns = None
		self.resizing = False
		self.keep_top = False
		self.ghost = None
		self.rebuild_job = None
		self.full_rebuild = False
		self.offset = None  # index of the first turn that is drawn
		self.last_day = None
		self.scroll_to = None
		self.page_end = None  # None: the newest cards; otherwise the end (exclusive) of the earlier page being read
		self.frozen_order = None  # keep older-page ordering stable while new pickup events arrive
		self.display_items = []
		self.drawn_limit = 2 * self.visible_cards
		for key, flag in (("mic_muted", "mic-muted.flag"), ("voice_muted", "voice-muted.flag")):
			if key in saved:  # restore the mute states of the last session
				try:
					if saved[key]:
						open(os.path.join(folder, flag), "w").close()
					elif os.path.exists(os.path.join(folder, flag)):
						os.remove(os.path.join(folder, flag))
				except OSError:
					pass
		self.stopped_since = None
		self.terminal_notice_key = None
		self.terminal_notice_process = None
		self.signature = None
		self.busy_word = "Thinking"
		self.last_region = None
		self.rendered = []
		self.cards_h = 0       # height of the finished cards on the canvas
		self.content_h = 0     # cards plus the Thinking/Working card and the card of the sentence being spoken
		self.tail_key = None
		self.think_item = None
		self.live_item = None
		self.hint_item = None
		self.last_bot_item = None
		self.last_bot_string = ""
		self.highlight_state = None
		self.voice_value = 0
		self.last_voice_position = None
		self.button_count = 0
		self.copy_cards = []  # (card rectangle, full text, width taken by the x, icon row height) of each finished card
		self.hover_rect = None
		self.menu_text = None
		self._drag_ok = True
		try:
			live_chat_taskbar.set_app_identity()
		except (AttributeError, OSError):
			self.log_error()
		self.root = tk.Tk()
		root = self.root
		image = self.chat_icon()
		self.chat_icons = (image.zoom(2), image, image.subsample(2))
		root.iconphoto(False, *self.chat_icons)
		self.f_body = tkfont.Font(root=root, family=self.font_family, size=self.font_size)
		self.f_live = tkfont.Font(root=root, family=self.font_family, size=self.font_size, slant="italic")
		self.f_tag = tkfont.Font(root=root, family="Segoe UI", size=8)
		self.f_date = tkfont.Font(root=root, family="Segoe UI", size=9)
		self.f_button = tkfont.Font(root=root, family="Segoe UI", size=10)
		root.title("Live conversation")
		root.overrideredirect(True)
		root.attributes("-topmost", self.always_on_top)
		root.attributes("-alpha", self.opacity / 100.0)
		root.configure(bg=BG)

		import live_chat_usage
		import live_chat_uia
		self.usage_module = live_chat_usage
		self.usage_reader = live_chat_uia.ResponseUsageReader(self.folder)
		self.usage = live_chat_usage.UsageAnimation()
		self.usage_job = None
		self.usage_next_poll = 0.0
		self.usage_text = None
		self.usage_note = ""
		try:
			self.usage_animations = live_chat_usage.animations_enabled()
		except OSError as error:
			self.usage_animations = False
			self.usage_note = str(error)

		self.top = tk.Frame(root, bg=BG)
		self.top.pack(fill="x", padx=14, pady=(10, 4))
		self.dot = tk.Canvas(self.top, width=14, height=14, bg=BG, highlightthickness=0)
		self.dot.pack(side="left")
		self.dot_item = self.dot.create_oval(2, 2, 12, 12, fill=AMBER, outline="")
		self.state = tk.Label(self.top, text="Starting", bg=BG, fg=FG, font=("Segoe UI Semibold", 11), anchor="w")

		self.close_btn = tk.Canvas(self.top, width=28, height=28, bg=BG, highlightthickness=0, cursor="hand2")
		self.close_btn.pack(side="right", padx=(10, 0))
		self.close_btn.create_oval(1, 1, 27, 27, fill=SURFACE, outline=EDGE)
		self.close_btn.create_line(9, 9, 19, 19, fill=FG, width=2)
		self.close_btn.create_line(19, 9, 9, 19, fill=FG, width=2)
		self.close_btn.bind("<Button-1>", lambda event: (self.close_and_stop(), "break")[1])
		self.min_btn = tk.Canvas(self.top, width=28, height=28, bg=BG, highlightthickness=0, cursor="hand2")  # collapses the window to its header line
		self.min_btn.pack(side="right", padx=(10, 0))
		self.min_btn.bind("<Button-1>", lambda event: (self.toggle_collapsed(), "break")[1])
		self.draw_min_button()
		self.pin_var = tk.BooleanVar(master=root, value=self.always_on_top)
		self.pin_off_image, self.pin_on_image = self.pin_image(False), self.pin_image(True)
		self.pin_btn = tk.Checkbutton(self.top, image=self.pin_off_image, selectimage=self.pin_on_image,
				variable=self.pin_var, command=self.toggle_topmost, indicatoron=False, bg=BG, activebackground=BG,
				selectcolor=BG, borderwidth=0, highlightthickness=0, padx=0, pady=0, relief="flat",
				offrelief="flat", cursor="hand2")
		self.pin_btn.pack(side="right", padx=(4, 0))
		self.pin_btn.bind("<Button-1>", lambda event: (self.pin_btn.invoke(), "break")[1])
		self.pin_btn.bind("<B1-Motion>", lambda event: "break")
		self.pin_btn.bind("<ButtonRelease-1>", lambda event: "break")
		self.pin_btn.bind("<Enter>", self.show_pin_tooltip)
		self.pin_btn.bind("<Leave>", self.hide_pin_tooltip)
		self.settings_btn = tk.Canvas(self.top, width=28, height=28, bg=BG, highlightthickness=0, cursor="hand2")
		self.settings_btn.pack(side="right", padx=(4, 0))
		self.settings_btn.create_oval(1, 1, 27, 27, fill=SURFACE, outline=EDGE)
		self.settings_btn.create_text(14, 14, text="\u2699", fill=FG, font=("Segoe UI Symbol", 14))
		self.settings_btn.bind("<Button-1>", lambda event: (self.open_settings(), "break")[1])
		self.buttons = [self.close_btn, self.min_btn, self.pin_btn, self.settings_btn]
		# Right to left: close, minimize, pin, settings, speaker level and button, microphone level and button.
		for attribute, flag, meter_attribute, meter_colour in (("voice_btn", "voice-muted.flag", "voice_level", self.colors["voice_bar"]), ("mic_btn", "mic-muted.flag", "mic_level", self.colors["mic_bar"])):
			meter = tk.Canvas(self.top, width=METER_WIDTH, height=METER_HEIGHT, bg=SURFACE, highlightthickness=0)
			meter.pack(side="right", padx=(0, 6))
			voice = flag.startswith("voice")
			if voice:  # the speaker bar is also the volume control: click or drag it
				meter.track = meter.create_rectangle(0, 2, 0, METER_HEIGHT - 2, fill="#2a4d78", outline="")
			meter.bar = meter.create_rectangle(0, 2, 0, METER_HEIGHT - 2, fill=meter_colour, outline="")
			if voice:
				meter.knob = meter.create_line(0, 0, 0, METER_HEIGHT, fill=FG, width=2)
				meter.configure(cursor="hand2")
				meter.bind("<Button-1>", self.set_volume)
				meter.bind("<B1-Motion>", self.set_volume)
				self.buttons.append(meter)
			setattr(self, meter_attribute, meter)
			button = tk.Canvas(self.top, width=32, height=32, bg=BG, highlightthickness=0, cursor="hand2")
			button.pack(side="right", padx=(0, 4))
			button.bind("<Button-1>", lambda event, name=flag: (self.toggle_flag(name), "break")[1])
			setattr(self, attribute, button)
			self.buttons.append(button)
		self.state.pack(side="left", padx=(8, 0), fill="x", expand=True)

		self.usage_row = tk.Frame(root, bg=BG)
		self.usage_inner = tk.Frame(self.usage_row, bg=BG)
		self.usage_inner.pack()
		self.usage_bolt = tk.Canvas(self.usage_inner, width=26, height=26, bg=BG, highlightthickness=0)
		self.usage_bolt.pack(side="left")
		self.usage_bolt_item = self.usage_bolt.create_polygon(14, 2, 5, 14, 12, 14, 9, 24, 21, 11, 14, 11, fill=BLUE, outline="")
		self.usage_label = tk.Label(self.usage_inner, text=self.usage.label(), bg=BG, fg=BLUE,
				font=("Segoe UI Semibold", 10), justify="left", wraplength=max(240, self.width - 68))
		self.usage_label.pack(side="left", padx=(2, 0))

		self.body = tk.Frame(root, bg=BG)
		self.body.pack(fill="x", padx=12, pady=(0, 10))
		self.canvas = tk.Canvas(self.body, bg=BG, highlightthickness=0, height=40, width=self.canvas_w,
								selectbackground="#ffd866", selectforeground="#1b1f2a")  # the spoken word is shown as the canvas selection
		self.scrollbar = tk.Scrollbar(self.body, orient="vertical", command=self.canvas.yview, width=12)
		self.canvas.configure(yscrollcommand=self.scrollbar.set)
		self.canvas.pack(side="left")
		self.scrollbar_shown = False

		self.menu = tk.Menu(root, tearoff=0)
		self.menu.add_command(label="Copy text", command=lambda: self.copy_text(self.menu_text), state="disabled")  # entry 0: enabled over a card
		self.canvas.bind("<Motion>", lambda event: self.hover_card(event.x, event.y))
		self.canvas.bind("<Leave>", lambda _event: self.hover_card(-1, -1))
		self.menu.add_command(label="Mute microphone", command=lambda: self.toggle_flag("mic-muted.flag"))  # entry 1
		self.menu.add_command(label="Mute speaker", command=lambda: self.toggle_flag("voice-muted.flag"))  # entry 2
		self.menu.add_command(label="Clear view (the conversation is kept)", command=self.clear_conversation)
		self.menu.add_checkbutton(label="Always on top", variable=self.pin_var, command=self.toggle_topmost)
		self.menu.add_command(label="Auto height", command=self.auto_height)
		self.menu.add_command(label="Settings...", command=self.open_settings)
		self.menu.add_command(label="Close live chat", command=self.close_and_stop)
		root.protocol("WM_DELETE_WINDOW", self.close_and_stop)
		self.bind_all_children(root)
		for part in (self.top, self.dot, self.state):  # the title bar shows the four-way arrow, as it moves the window when dragged
			part.configure(cursor="fleur")

		# Resize grip in the bottom-right corner: drag to change the width and the height of the card area.
		self.grip = tk.Canvas(root, width=18, height=18, bg=BG, highlightthickness=0, cursor="size_nw_se")
		self.grip.create_line(4, 14, 14, 4, fill=MUTED, width=1)
		self.grip.create_line(8, 14, 14, 8, fill=MUTED, width=1)
		self.grip.create_line(12, 14, 14, 12, fill=MUTED, width=1)
		self.grip.place(relx=1.0, rely=1.0, anchor="se")
		self.grip.bind("<ButtonPress-1>", self.start_resize)
		self.grip.bind("<B1-Motion>", self.resize)
		self.grip.bind("<ButtonRelease-1>", self.end_resize)

		root.update_idletasks()
		layout, screen = live_chat_settings.screen_layout()
		screen_left, screen_top, screen_w, screen_h = screen or (0, 0, root.winfo_screenwidth(), root.winfo_screenheight())
		x, y = screen_left + (screen_w - self.width) // 2, screen_top + screen_h - root.winfo_reqheight() - 90
		place = self.positions.get(layout)
		if place is None and not self.positions:  # a place saved before positions were kept per layout
			if isinstance(saved.get("x"), int) and isinstance(saved.get("bottom"), int):
				place = {"x": saved["x"], "bottom": saved["bottom"]}
		if place is not None:  # same place as when it was last closed on this arrangement of the monitors
			x = min(max(screen_left, place["x"]), screen_left + max(0, screen_w - 120))
			y = min(max(screen_top, place["bottom"] - root.winfo_reqheight()), screen_top + max(0, screen_h - 120))
		root.geometry("%dx%d+%d+%d" % (self.width, root.winfo_reqheight(), x, y))
		root.update()
		no_activate(root)
		try:
			if sys.platform == "win32":
				self.taskbar = live_chat_taskbar.TaskbarButton(root, self.chat_icons, lambda: self.always_on_top,
						self.close_and_stop, self.log_error)
		except (tk.TclError, OSError):
			self.log_error()  # the pill works without a taskbar button
		self.apply_volume()
		if saved.get("collapsed"):  # same state as when it was last closed
			self.toggle_collapsed(keep_top=False)  # the saved place is the bottom edge
		self.tick()

	def set_metrics(self):
		"""Derive the card sizes from the window width."""
		self.canvas_w = self.width - 24 - 14
		self.card_wrap = max(180, self.width - 170)

	def start_resize(self, event):
		"""Dragging the grip shows a translucent outline; the pill itself changes size once, when the mouse is released."""
		self._resize_from = (event.x_root, event.y_root, self.width, self.cards_max)
		self._pending = (self.width, self.cards_max)
		self.ghost = tk.Toplevel(self.root)
		self.ghost.overrideredirect(True)
		self.ghost.attributes("-topmost", True)
		self.ghost.attributes("-alpha", 0.35)
		self.ghost.configure(bg=BLUE)
		self.ghost.geometry("%dx%d+%d+%d" % (self.root.winfo_width(), self.root.winfo_height(), self.root.winfo_x(), self.root.winfo_y()))
		self.ghost.update_idletasks()
		no_activate(self.ghost)
		return "break"  # do not let the window-drag handler on the toplevel also react

	def end_resize(self, event=None):
		if self.ghost is None:
			return "break"
		self.ghost.destroy()
		self.ghost = None
		self.width, self.cards_max = self._pending
		self.fixed_height = True
		self.set_metrics()
		self.canvas.config(width=self.canvas_w)
		self.usage_label.config(wraplength=max(240, self.width - 68))
		self.resizing = True  # keep the top-left corner where it is
		self.rewrap()  # redraw the cards once, with the new wrap width
		self.fit()
		self.resizing = False
		self.save_state()
		return "break"

	def resize(self, event):
		if self.ghost is None:
			return "break"
		x0, y0, width0, cards0 = self._resize_from
		width = min(max(width0 + event.x_root - x0, MIN_WIDTH), MAX_WIDTH)
		cards = min(max(cards0 + event.y_root - y0, MIN_CARDS), MAX_CARDS)
		self._pending = (width, cards)
		height = self.root.winfo_height() + (cards - (cards0 if self.fixed_height else min(self.content_h, cards0)))
		self.ghost.geometry("%dx%d+%d+%d" % (width, max(80, height), self.root.winfo_x(), self.root.winfo_y()))
		return "break"

	def open_settings(self):
		if self.settings_dialog is not None:
			try:
				self.settings_dialog.window.lift()
				return
			except tk.TclError:
				self.settings_dialog = None
		self.settings_dialog = live_chat_settings.SettingsDialog(self)

	def set_font_size(self, value):
		"""Change the size of the card text (the settings slider and Ctrl + mouse wheel); it applies at once."""
		value = int(min(max(round(value), live_chat_settings.FONT_RANGE[0]), live_chat_settings.FONT_RANGE[1]))
		if value == self.font_size:
			return
		self.font_size = value
		self.f_body.configure(size=value)
		self.f_live.configure(size=value)
		self.rewrap()
		self.fit()
		self.save_state()
		if self.settings_dialog is not None:
			self.settings_dialog.font.set(value)

	def set_visible_cards(self, value):
		value = int(min(max(round(value / 10.0) * 10, live_chat_settings.CARDS_RANGE[0]), live_chat_settings.CARDS_RANGE[1]))
		if value == self.visible_cards:
			return
		self.visible_cards = value
		self.drawn_limit = 2 * value
		self.offset = None
		self.page_end = None
		self.frozen_order = None
		self.rewrap()
		self.save_state()

	def set_pause_seconds(self, value):
		value = round(min(max(value, live_chat_settings.PAUSE_RANGE[0]), live_chat_settings.PAUSE_RANGE[1]), 1)
		current = self.pause_seconds if self.pause_seconds is not None else self.default_pause
		if value == current:  # a slider that was only positioned (dialog opened or reset) is not a change
			return
		self.pause_seconds = value
		live_chat_settings.write_pause_file(self.folder, self.pause_seconds)
		self.save_state()

	def apply_colours(self):
		"""The colours in use are the theme's own with the person's choices on top; show them."""
		self.colors = live_chat_settings.theme_colors(self.theme, self.color_overrides)
		self.mic_level.itemconfig(self.mic_level.bar, fill=self.colors["mic_bar"])
		self.voice_level.itemconfig(self.voice_level.bar, fill=self.colors["voice_bar"])
		self.rewrap()

	def set_colour(self, key, colour):
		if colour == live_chat_settings.THEMES[self.theme]["colors"][key]:
			self.color_overrides.pop(key, None)
		else:
			self.color_overrides[key] = colour
		self.apply_colours()
		self.save_state()

	def set_theme(self, theme):
		"""Switch between the dark, light and high-contrast themes: every widget is recoloured and the cards are redrawn."""
		if theme == self.theme or theme not in live_chat_settings.THEMES:
			return
		mapping = live_chat_settings.palette_map(self.theme, theme)
		self.theme = theme
		apply_palette(theme)
		self.ui = live_chat_settings.THEMES[theme]["ui"]
		self.recolour(self.root, mapping)  # includes the settings window, a child of the root; recolouring it twice would map the new colours again
		self.pin_off_image, self.pin_on_image = self.pin_image(False), self.pin_image(True)
		self.pin_btn.configure(image=self.pin_off_image, selectimage=self.pin_on_image)
		self.canvas.configure(selectforeground=BG)
		self.draw_min_button()
		for button in (self.mic_btn, self.voice_btn):
			button.drawn_state = None
		self.update_buttons()
		self.apply_colours()
		self.save_state()
		if self.settings_dialog is not None:
			self.settings_dialog.sync()

	def recolour(self, widget, mapping):
		"""Replace the old theme's colours by the new theme's on a widget, its canvas items and its children (the cards are redrawn instead)."""
		for option in RECOLOUR_OPTIONS:
			try:
				value = str(widget.cget(option)).lower()
				if value in mapping:
					widget.configure(**{option: mapping[value]})
			except tk.TclError:
				pass
		if isinstance(widget, tk.Canvas) and widget is not self.canvas:
			for item in widget.find_all():
				for option in ("fill", "outline"):
					try:
						value = str(widget.itemcget(item, option)).lower()
						if value in mapping:
							widget.itemconfigure(item, **{option: mapping[value]})
					except tk.TclError:
						pass
		for child in widget.winfo_children():
			self.recolour(child, mapping)

	def set_opacity(self, value):
		value = int(min(max(round(value), live_chat_settings.OPACITY_RANGE[0]), live_chat_settings.OPACITY_RANGE[1]))
		if value == self.opacity:
			return
		self.opacity = value
		self.root.attributes("-alpha", value / 100.0)
		self.save_state()

	def set_speech_rate(self, value):
		value = int(min(max(round(value), live_chat_settings.RATE_RANGE[0]), live_chat_settings.RATE_RANGE[1]))
		if value == self.speech_rate:
			return
		self.speech_rate = value
		live_chat_settings.write_rate_file(self.folder, value)
		self.save_state()

	def set_mic_threshold(self, value):
		value = round(min(max(value, live_chat_settings.THRESHOLD_RANGE[0]), live_chat_settings.THRESHOLD_RANGE[1]), 1)
		current = self.mic_threshold if self.mic_threshold is not None else live_chat_settings.DEFAULT_THRESHOLD
		if value == current:
			return
		self.mic_threshold = value
		live_chat_settings.write_threshold_file(self.folder, value)
		self.save_state()

	def set_input_device(self, name):
		if name == self.input_device:
			return
		self.input_device = name
		live_chat_settings.write_input_file(self.folder, name)
		self.save_state()

	def set_voice(self, name):
		if name == self.voice:
			return
		self.voice = name
		live_chat_settings.write_voice_file(self.folder, name)
		self.save_state()

	def set_acknowledge(self, on):
		on = bool(on)
		if on == self.acknowledge:
			return
		self.acknowledge = on
		live_chat_settings.write_acknowledge_flag(self.folder, on)
		self.save_state()

	def set_highlight_word(self, on):
		on = bool(on)
		if on == self.highlight_word:
			return
		self.highlight_word = on
		if not on:
			self.canvas.select_clear()
			self.highlight_state = None
		self.save_state()

	def set_show_time(self, on):
		on = bool(on)
		if on == self.show_time:
			return
		self.show_time = on
		self.rewrap()
		self.save_state()

	def set_font_family(self, name):
		if not name or name == self.font_family:
			return
		self.font_family = name
		self.f_body.configure(family=name)
		self.f_live.configure(family=name)
		self.rewrap()
		self.fit()
		self.save_state()

	def set_card_padding(self, value):
		value = int(min(max(round(value), live_chat_settings.PADDING_RANGE[0]), live_chat_settings.PADDING_RANGE[1]))
		if value == self.pad_x:
			return
		self.pad_x = value
		self.rewrap()
		self.fit()
		self.save_state()

	def set_card_spacing(self, value):
		value = int(min(max(round(value), live_chat_settings.SPACING_RANGE[0]), live_chat_settings.SPACING_RANGE[1]))
		if value == self.gap:
			return
		self.gap = value
		self.rewrap()
		self.fit()
		self.save_state()

	def set_auto_height(self, on):
		self.fixed_height = not on
		self.save_state()

	def reset_settings(self):
		defaults = live_chat_settings.clean_settings({})
		self.color_overrides = {}
		self.set_theme(defaults["theme"])
		self.apply_colours()
		self.set_font_family(defaults["font_family"])
		self.set_font_size(defaults["font_size"])
		self.set_card_padding(defaults["card_padding"])
		self.set_card_spacing(defaults["card_spacing"])
		self.set_opacity(defaults["opacity"])
		self.set_visible_cards(defaults["visible_cards"])
		self.set_show_time(defaults["show_time"])
		self.set_highlight_word(defaults["highlight_word"])
		self.set_auto_height(True)
		self.set_speech_rate(defaults["speech_rate"])
		self.set_acknowledge(defaults["acknowledge"])
		self.set_input_device(None)
		self.set_voice(None)
		self.pause_seconds = None
		live_chat_settings.write_pause_file(self.folder, None)
		self.mic_threshold = None
		live_chat_settings.write_threshold_file(self.folder, None)
		self.save_state()

	def auto_height(self):
		"""Go back to a height that follows the conversation."""
		self.fixed_height = False
		self.save_state()

	def speak_terminal_notice(self, state, status):
		text = terminal_notice_text(state)
		if not text or os.path.exists(self.flag_path("closed.flag")) or os.path.exists(self.flag_path("stop.flag")):
			return
		key = (state, status.get("pid"), status.get("startedUtc"), status.get("updatedUtc"))
		if key == self.terminal_notice_key:
			return
		self.terminal_notice_key = key
		script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "Speak-InPill.ps1")
		powershell = os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
		try:
			with open(os.path.join(self.folder, "terminal-notice.log"), "a", encoding="utf-8") as log:
				self.terminal_notice_process = subprocess.Popen(
					[powershell, "-NoProfile", "-NonInteractive", "-File", script, "-Folder", self.folder, "-Text", text, "-TerminalNotice"],
					stdout=log, stderr=subprocess.STDOUT, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
		except OSError:
			self.log_error()

	def rewrap(self):
		self.rebuild_job = None
		self.signature = None
		self.rendered = []
		self.full_rebuild = True  # cards must be redrawn with the new wrap width, not just appended

	def bind_all_children(self, widget):
		widget.bind("<MouseWheel>", self.on_wheel)
		if widget not in self.buttons:  # the mute buttons keep their own click handler
			widget.bind("<ButtonPress-1>", self.start_drag)
			widget.bind("<B1-Motion>", self.drag)
			widget.bind("<ButtonRelease-1>", lambda event: self.save_state())
		widget.bind("<Button-3>", self.show_menu)
		for child in widget.winfo_children():
			self.bind_all_children(child)

	def flag_path(self, name):
		return os.path.join(self.folder, name)

	def toggle_flag(self, name):
		"""Mute or unmute by creating or removing a flag file that the listener and Speak-InPill.ps1 check."""
		try:
			if os.path.exists(self.flag_path(name)):
				os.remove(self.flag_path(name))
			else:
				open(self.flag_path(name), "w").close()
		except OSError:
			pass
		self.update_buttons()
		self.save_state()

	def save_state(self):
		"""Remember where the pill is (x and bottom edge) and the mute states, for the next start."""
		x, bottom = self.root.winfo_x(), self.root.winfo_y() + self.root.winfo_height()
		self.positions[live_chat_settings.screen_layout()[0]] = {"x": x, "bottom": bottom}
		if self.settings_dialog is not None:
			self.settings_dialog.auto_var.set(not self.fixed_height)
		save_settings(self.folder, {"x": x, "bottom": bottom,
									"width": self.width, "cards_max": self.cards_max, "fixed_height": self.fixed_height,
									"mic_muted": os.path.exists(self.flag_path("mic-muted.flag")),
									"voice_muted": os.path.exists(self.flag_path("voice-muted.flag")), "voice_volume": self.voice_volume, "collapsed": self.collapsed, "always_on_top": self.always_on_top,
																		"font_size": self.font_size, "visible_cards": self.visible_cards, "pause_seconds": self.pause_seconds, "colors": self.color_overrides,
														"mic_threshold": self.mic_threshold, "opacity": self.opacity, "speech_rate": self.speech_rate, "card_padding": self.pad_x, "card_spacing": self.gap,
														"acknowledge": self.acknowledge, "highlight_word": self.highlight_word, "show_time": self.show_time, "font_family": self.font_family, "input_device": self.input_device, "voice": self.voice,
														"theme": self.theme, "positions": self.positions})

	def chat_icon(self):
		"""A speech bubble with a microphone, for the taskbar."""
		image = tk.PhotoImage(master=self.root, width=32, height=32)
		for box in ((5, 3, 27, 24), (3, 5, 29, 22), (4, 4, 28, 23), (6, 24, 12, 26), (6, 26, 10, 28), (6, 28, 8, 30)):
			image.put(BLUE, to=box)
		for box in ((15, 6, 17, 16), (14, 7, 18, 15), (13, 8, 19, 14), (11, 12, 13, 16), (19, 12, 21, 16),
				(12, 16, 20, 18), (15, 18, 17, 20), (12, 20, 20, 22)):
			image.put("#ffffff", to=box)
		return image

	def pin_image(self, pinned):
		"""A push pin: filled blue when pinned, a grey outline when not."""
		image = tk.PhotoImage(master=self.root, width=24, height=24)
		for left, top, right, bottom in ((8, 3, 16, 5), (9, 5, 15, 11), (6, 11, 18, 13), (11, 13, 13, 21)):
			if pinned:
				image.put(BLUE, to=(left, top, right, bottom))
			else:
				for edge in ((left, top, right, top + 1), (left, bottom - 1, right, bottom),
						(left, top, left + 1, bottom), (right - 1, top, right, bottom)):
					image.put(MUTED, to=edge)
		return image

	def toggle_topmost(self):
		self.always_on_top = bool(self.pin_var.get())
		self.hide_pin_tooltip()
		if self.taskbar is not None:
			self.taskbar.forget()
		self.root.attributes("-topmost", self.always_on_top)
		self.save_state()

	def show_pin_tooltip(self, event=None):
		self.hide_pin_tooltip()
		tooltip = self.pin_tooltip = tk.Toplevel(self.root)
		tooltip.withdraw()
		tooltip.overrideredirect(True)
		tooltip.attributes("-topmost", True)
		tk.Label(tooltip, text="Always on top: " + ("On" if self.always_on_top else "Off"), bg=BG, fg=FG, padx=6, pady=4).pack()
		tooltip.update_idletasks()
		x = max(0, min(self.pin_btn.winfo_rootx(), self.root.winfo_screenwidth() - tooltip.winfo_reqwidth()))
		tooltip.geometry("+%d+%d" % (x, self.pin_btn.winfo_rooty() + self.pin_btn.winfo_height() + 4))
		no_activate(tooltip)
		tooltip.deiconify()

	def hide_pin_tooltip(self, event=None):
		tooltip, self.pin_tooltip = self.pin_tooltip, None
		if tooltip is not None:
			tooltip.destroy()

	def close_pill(self):
		self.close_and_stop()

	def close_and_stop(self):
		"""Block new speech first, then stop only recorded owned processes and reconcile the session."""
		if self.closing:
			return
		self.closing = True
		self.close_error = None
		self.stop_usage_animation()
		try:
			self.save_state()
			for name in ("closed.flag", "stop.flag"):
				with open(self.flag_path(name), "w", encoding="utf-8") as handle:
					handle.write("closed")
			reader = getattr(self, "usage_reader", None)
			if reader is not None:
				reader.close()
			stop_script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "Stop-LiveChat.ps1")
			if not os.path.isfile(stop_script):
				raise OSError("Stop-LiveChat.ps1 is missing; restore the live-chat scripts before retrying close.")
			powershell = os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
			result = subprocess.run([powershell, "-NoProfile", "-NonInteractive", "-File", stop_script,
									 "-Data", self.folder, "-KeepPill"], capture_output=True, text=True, timeout=20,
									 creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
			with open(self.flag_path("shutdown.log"), "a", encoding="utf-8") as handle:
				handle.write(result.stdout + result.stderr)
			if result.returncode:
				raise OSError("Owned shutdown failed; see shutdown.log. Retry close after correcting the reported ownership or setup error.")
		except (OSError, subprocess.TimeoutExpired) as error:
			self.log_error()
			self.close_error = "Close failed: " + str(error)
			self.state.config(text=self.close_error, fg=RED)
			self.closing = False
			return
		self.root.destroy()

	def update_buttons(self):
		for button, name, draw in ((self.mic_btn, "mic-muted.flag", self.draw_mic), (self.voice_btn, "voice-muted.flag", self.draw_speaker)):
			muted = os.path.exists(self.flag_path(name))
			stopped = getattr(self, "stopped", False)
			if getattr(button, "drawn_state", None) == (muted, stopped):
				continue
			button.drawn_state = (muted, stopped)
			button.delete("all")
			fill, outline, glyph = ("#4a2326", "#a04048", "#ffb4b4") if muted else ("#25402f", "#2f6b47", USER_TEXT)
			if stopped:
				fill, outline, glyph = BG, MUTED, MUTED
			button.create_oval(1, 1, 31, 31, fill=fill, outline=outline)
			draw(button, glyph)
			if muted:
				button.create_line(9, 9, 23, 23, fill=BG, width=5)
				button.create_line(9, 9, 23, 23, fill="#ff6b72", width=2)

	@staticmethod
	def draw_mic(canvas, colour):
		canvas.create_oval(12, 6, 20, 14, fill=colour, outline=colour)
		canvas.create_oval(12, 11, 20, 19, fill=colour, outline=colour)
		canvas.create_rectangle(12, 10, 20, 15, fill=colour, outline=colour)
		canvas.create_arc(9, 11, 23, 24, start=180, extent=180, style="arc", outline=colour, width=2)
		canvas.create_line(16, 24, 16, 27, fill=colour, width=2)
		canvas.create_line(12, 27, 20, 27, fill=colour, width=2)

	@staticmethod
	def draw_speaker(canvas, colour):
		canvas.create_polygon(8, 13, 12, 13, 17, 9, 17, 23, 12, 19, 8, 19, fill=colour, outline=colour)
		canvas.create_arc(14, 11, 22, 21, start=-50, extent=100, style="arc", outline=colour, width=2)
		canvas.create_arc(12, 7, 26, 25, start=-50, extent=100, style="arc", outline=colour, width=2)

	def on_wheel(self, event):
		if event.state & 0x0004:  # Ctrl + wheel: the font size
			self.set_font_size(self.font_size + (1 if event.delta > 0 else -1))
			return "break"
		self.canvas.yview_scroll(int(-event.delta / 120) * 2, "units")
		self.hover_card(event.x_root - self.canvas.winfo_rootx(), event.y_root - self.canvas.winfo_rooty())

	def start_drag(self, event):
		# a press on a page button on the canvas is a click, not the start of a window drag
		self._drag_ok = not (event.widget is self.canvas and "button" in self.canvas.gettags("current"))
		self._dx, self._dy = event.x_root - self.root.winfo_x(), event.y_root - self.root.winfo_y()

	def drag(self, event):
		if self._drag_ok:
			self.root.geometry("+%d+%d" % (event.x_root - self._dx, event.y_root - self._dy))

	def show_menu(self, event):
		card = self.card_at(event.x, event.y) if event.widget is self.canvas else None
		self.menu_text = card[1] if card else None
		self.menu.entryconfig(0, state="normal" if card else "disabled")
		for index, flag, what in ((1, "mic-muted.flag", "microphone"), (2, "voice-muted.flag", "speaker")):
			self.menu.entryconfig(index, label=("Unmute " if os.path.exists(self.flag_path(flag)) else "Mute ") + what)
		self.menu.tk_popup(event.x_root, event.y_root)
		return "break"  # the window's binding also covers every child, so the menu would open a second time

	def card_at(self, x, y):
		"""The finished card under a point of the canvas widget, or None."""
		canvas = self.canvas
		if not (0 <= x < canvas.winfo_width() and 0 <= y < canvas.winfo_height()):
			return None
		x, y = canvas.canvasx(x), canvas.canvasy(y)
		for card in self.copy_cards:
			box = canvas.coords(card[0])
			if box and box[0] <= x <= box[2] and box[1] <= y <= box[3]:
				return card
		return None

	def hover_card(self, x, y):
		"""Show the copy icon on the card under the mouse only."""
		card = self.card_at(x, y)
		rect = card[0] if card else None
		if rect == self.hover_rect and (rect is None or self.canvas.find_withtag("copyicon")):
			return
		self.hover_rect = rect
		self.canvas.delete("copyicon")
		if card:
			self.draw_copy_icon(card)

	def draw_copy_icon(self, card):
		canvas = self.canvas
		rect, text, cancel_w, row = card
		box = canvas.coords(rect)
		right, top = box[2] - cancel_w - 3, box[1] + 2
		fill = canvas.itemcget(rect, "fill")
		tags = ("button", "copyicon")
		canvas.create_rectangle(right - COPY_W + 2, top, right, top + row, fill=fill, outline="", tags=tags)
		x, y = right - COPY_W // 2 - 4, top + row // 2 - 6
		for dx, dy in ((0, 0), (3, 3)):  # two overlapping sheets
			canvas.create_rectangle(x + dx, y + dy, x + dx + 8, y + dy + 10, fill=fill, outline=MUTED, tags=tags + ("copylines",))
		canvas.tag_bind("copyicon", "<Button-1>", lambda _event, value=text: self.copy_text(value))
		canvas.tag_bind("copyicon", "<Enter>", lambda _event: (canvas.config(cursor="hand2"), canvas.itemconfig("copylines", outline=BLUE)))
		canvas.tag_bind("copyicon", "<Leave>", lambda _event: (canvas.config(cursor=""), canvas.itemconfig("copylines", outline=MUTED)))

	def copy_text(self, text):
		"""Put a card's words, without name or time, on the clipboard; the icon turns green as the confirmation."""
		if not text:
			return
		self.root.clipboard_clear()
		self.root.clipboard_append(text)
		self.canvas.itemconfig("copylines", outline=GREEN)

	def clear_conversation(self):
		"""Hide the cards shown so far; the conversation files are not changed."""
		self.hidden_before = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
		self.page_end = None
		self.frozen_order = None
		self.full_rebuild = True
		self.signature = None

	def fit(self):
		"""Size the card area to its content (up to the maximum, then it scrolls) with hysteresis so it does not jitter."""
		self.root.update_idletasks()
		content = self.content_h
		wanted = self.cards_max if self.fixed_height else min(content, self.cards_max)
		current = int(self.canvas.cget("height"))
		if current != wanted and (self.fixed_height or wanted > current or wanted < current - 48):
			self.canvas.config(height=wanted)
		bar = content > wanted
		if bar != self.scrollbar_shown:
			if bar:
				self.scrollbar.pack(side="right", fill="y")
			else:
				self.scrollbar.pack_forget()
			self.scrollbar_shown = bar
		self.root.update_idletasks()
		needed = self.root.winfo_reqheight()
		height = self.root.winfo_height()
		if needed != height or self.root.winfo_width() != self.width:
			bottom = self.root.winfo_y() + height
			top = self.root.winfo_y() if self.resizing or self.keep_top else max(0, bottom - needed)  # the grip and minimize keep the top-left corner; otherwise the bottom edge stays put
			screen_h = self.root.winfo_screenheight()
			if self.keep_top and not self.collapsed and top < screen_h:  # expanding near the bottom: stay on screen
				top = max(0, min(top, screen_h - needed))
			self.root.geometry("%dx%d+%d+%d" % (self.width, needed, self.root.winfo_x(), top))

	# ---- drawing on the canvas -------------------------------------------------------------------------------

	def draw_card(self, role, text, y, stamp=None, live=False, working=False, tags=(), queued=False, cancelled=False, cancel_utc=None, copy_text=None):
		"""Draw one card with its top edge at y; returns (the body text item, the card height). cancel_utc: a waiting card gets an x that cancels that sentence."""
		canvas = self.canvas
		user = role == "user"
		kind = "user_card" if user else ("work_card" if working else "bot_card")
		fill = self.colors[kind]
		text_colour, edge = live_chat_settings.card_style(kind, fill, self.theme)
		if live:  # the sentence being spoken: the user's colour, slightly toward the background
			fill = LIVE_CARD if self.colors["user_card"] == live_chat_settings.THEMES[self.theme]["colors"]["user_card"] else live_chat_settings.mix(fill, BG, 0.3)
		tag = ("You (speaking)" if live else "You") if user else "Copilot"
		if queued:  # said, but the agent has not picked it up yet: dimmed
			fill, text_colour, tag = ("#17251d", "#7f9a89", "You (waiting)") if self.theme == "dark" else (live_chat_settings.mix(self.colors["user_card"], BG, 0.5), MUTED, "You (waiting)")
		if cancelled:  # cancelled with the x: kept in the history, but the agent never receives it
			fill, text_colour, tag = ("#1b1b1b", "#6b6b6b", "You (cancelled)") if self.theme == "dark" else (SURFACE, MUTED, "You (cancelled)")
		if stamp is not None and self.show_time:
			tag += "   " + stamp.strftime("%I:%M:%S %p").lstrip("0")
		if len(text) <= MAX_CARD_CHARS:
			shown = text
		elif user:  # the sentence being spoken: the newest words matter
			shown = "..." + text[-MAX_CARD_CHARS:]
		else:  # Copilot's card: cut at the end, so the word highlight (offsets into the full text) stays right
			shown = text[:MAX_CARD_CHARS] + "..."
		tag_item = canvas.create_text(self.pad_x, y + TAG_TOP, anchor="nw", text=tag, fill=MUTED, font=self.f_tag, tags=tags)
		tag_box = canvas.bbox(tag_item)
		body_item = canvas.create_text(self.pad_x, tag_box[3], anchor="nw", text=shown + (" ..." if live else ""), fill=text_colour,
									   font=self.f_live if live else self.f_body, width=self.card_wrap, tags=tags)
		body_box = canvas.bbox(body_item)
		cancel_w = CANCEL_W if cancel_utc else 0
		width = max(tag_box[2] + cancel_w + (COPY_W if copy_text else 0), body_box[2]) + self.pad_x

		height = body_box[3] + BODY_BOTTOM - y
		rect = canvas.create_rectangle(0, y, width, y + height, fill=fill, outline=edge, tags=tags)
		canvas.tag_lower(rect, tag_item)
		items = [rect, tag_item, body_item]
		if cancel_utc:
			self.button_count += 1
			name = "btn%d" % self.button_count
			x_box = canvas.create_rectangle(width - cancel_w - 2, y + 2, width - 2, tag_box[3] + 2, fill=fill, outline="", tags=tags + ("button", name))
			x_text = canvas.create_text(width - cancel_w // 2 - 2, (y + 2 + tag_box[3] + 2) // 2, text="\u2715", fill=MUTED, font=self.f_tag, tags=tags + ("button", name))
			canvas.tag_bind(name, "<Button-1>", lambda _event, utc=cancel_utc: self.cancel_waiting(utc))
			canvas.tag_bind(name, "<Enter>", lambda _event: (canvas.config(cursor="hand2"), canvas.itemconfig(x_text, fill=RED)))
			canvas.tag_bind(name, "<Leave>", lambda _event: (canvas.config(cursor=""), canvas.itemconfig(x_text, fill=MUTED)))
			items += [x_box, x_text]
		dx = (self.canvas_w - width - 1) if user else 1  # your cards on the right, Copilot's on the left
		for item in items:
			canvas.move(item, dx, 0)
		if copy_text:
			self.copy_cards.append((rect, copy_text, cancel_w, tag_box[3] - y))
		return body_item, height

	def cancel_waiting(self, utc):
		"""The x on a waiting card: Wait-UserTurn.ps1 and Watch-Acknowledge.ps1 skip this sentence (cancelled.txt), so the agent never receives it."""
		try:
			with open(os.path.join(self.folder, "cancelled.txt"), "a", encoding="utf-8") as handle:
				handle.write(utc + "\n")
		except OSError:
			return
		self.signature = None  # redraw at the next tick

	def draw_date(self, stamp, y):
		self.canvas.create_text(self.canvas_w // 2, y + 6, anchor="n", font=self.f_date, fill=MUTED,
								text="%s, %d %s" % (stamp.strftime("%A"), stamp.day, stamp.strftime("%B %Y")))
		return self.f_date.metrics("linespace") + 8

	def draw_marker(self, text, stamp, y):
		"""A divider with a text in the middle: where a live chat started or ended; returns its height."""
		canvas = self.canvas
		label = text + ("   " + stamp.strftime("%I:%M:%S %p").lstrip("0") if stamp is not None else "")
		item = canvas.create_text(self.canvas_w // 2, y + 4, anchor="n", font=self.f_date, fill=BLUE, text=label, width=self.canvas_w - 40, justify="center")
		box = canvas.bbox(item)
		middle = (box[1] + box[3]) // 2
		if box[0] - 8 > 6:
			canvas.create_line(6, middle, box[0] - 8, middle, fill=MUTED)
			canvas.create_line(box[2] + 8, middle, self.canvas_w - 6, middle, fill=MUTED)
		return box[3] - y + 4

	def draw_button(self, text, command, y):
		"""A full-width page button; clicking it runs command."""
		canvas = self.canvas
		self.button_count += 1
		name = "btn%d" % self.button_count
		height = self.f_button.metrics("linespace") + 12
		canvas.create_rectangle(0, y, self.canvas_w, y + height, fill=BUTTON_FILL, outline="", tags=("button", name))
		canvas.create_text(self.canvas_w // 2, y + height // 2, text=text, fill=BLUE, font=self.f_button, tags=("button", name))
		canvas.tag_bind(name, "<Button-1>", lambda _event: command())
		canvas.tag_bind(name, "<Enter>", lambda _event: canvas.config(cursor="hand2"))
		canvas.tag_bind(name, "<Leave>", lambda _event: canvas.config(cursor=""))
		return height

	def add_turn(self, turn, y):
		"""Draw a finished card (and a date line first when the day changes); returns the y for the next one."""
		stamp = local_stamp(turn.get("utc", ""))
		if stamp is not None:
			day = stamp.date()
			if day != self.last_day and (self.last_day is not None or day != datetime.now().astimezone().date()):
				y += self.draw_date(stamp, y)
			self.last_day = day
		if turn["role"] == "marker":
			return y + self.draw_marker(turn["text"], stamp, y) + self.gap
		item, height = self.draw_card(turn["role"], turn["text"], y, stamp=stamp, queued=bool(turn.get("queued")), cancelled=bool(turn.get("cancelled")),
									  cancel_utc=turn.get("utc") if turn.get("queued") else None, copy_text=turn["text"])
		if turn["role"] == "bot":
			self.last_bot_item, self.last_bot_string, self.highlight_state = item, turn["text"], None
		return y + height + self.gap

	def show_older(self):
		"""Go to the page before the one that is drawn."""
		if not self.offset:
			return
		if self.page_end is None:
			self.frozen_order = [item_order_key(turn) for turn in self.display_items]
		self.page_end = self.offset
		self.scroll_to = 1.0  # continue reading from the newest card of that page
		self.full_rebuild = True
		self.signature = None

	def show_newer(self):
		"""Go to the next page; past the last one it returns to the live view."""
		if self.page_end is None:
			return
		self.page_end += self.visible_cards
		self.scroll_to = 0
		self.full_rebuild = True
		self.signature = None

	def update_voice_level(self, speaking):
		"""Speaker meter: it jumps with every word the agent speaks (speaking.json) and falls back between words; it stays empty while the voice is muted."""
		active = not speaking.get("done") and age_seconds(speaking.get("utc")) < 2
		position = (speaking.get("pos"), speaking.get("len")) if active else None
		if position is not None and position != self.last_voice_position:
			self.voice_value = 0.95 if self.voice_value < 0.7 else 0.6  # alternate a little, so it reads as sound rather than a steady bar
		self.last_voice_position = position
		self.voice_value = 0 if os.path.exists(self.flag_path("voice-muted.flag")) or not active else self.voice_value * 0.82
		self.voice_level.coords(self.voice_level.bar, 0, 2, self.voice_value * self.voice_volume / 100.0 * METER_WIDTH, METER_HEIGHT - 2)

	def draw_min_button(self):
		"""A dash to collapse the window, a small square to expand it again."""
		button = self.min_btn
		button.delete("all")
		button.create_oval(1, 1, 27, 27, fill=SURFACE, outline=EDGE)
		if self.collapsed:
			button.create_rectangle(9, 9, 19, 19, outline=FG, width=2)
		else:
			button.create_line(9, 18, 19, 18, fill=FG, width=2)

	def toggle_collapsed(self, keep_top=True):
		"""Minimize: hide the cards and the resize grip so only the header line remains (the window has no taskbar button to minimize to)."""
		self.collapsed = not self.collapsed
		self.keep_top = keep_top  # stays set until the next refresh, which may add cards that arrived while minimized
		if self.collapsed:
			self.usage_row.pack_forget()
			self.stop_usage_animation()
			self.body.pack_forget()
			self.grip.place_forget()
		else:
			self.body.pack(fill="x", padx=12, pady=(0, 10))
			self.grip.place(relx=1.0, rely=1.0, anchor="se")
			self.signature = None
			self.seen_turns = None
		self.draw_min_button()
		self.fit()
		self.save_state()

	def set_volume(self, event):
		"""Click or drag the speaker bar to set the volume of the agent's voice (0 to 100 percent, in steps of 5)."""
		self.voice_volume = min(100, max(0, int(round(event.x * 100.0 / METER_WIDTH / 5.0)) * 5))
		self.apply_volume()
		return "break"

	def apply_volume(self):
		"""Write the volume for Speak-InPill.ps1 (voice-volume.txt), draw it on the speaker bar and remember it."""
		try:
			with open(self.flag_path("voice-volume.txt"), "w", encoding="utf-8") as handle:
				handle.write(str(self.voice_volume))
		except OSError:
			pass
		width = self.voice_volume * METER_WIDTH / 100.0
		self.voice_level.coords(self.voice_level.track, 0, 2, width, METER_HEIGHT - 2)
		self.voice_level.coords(self.voice_level.knob, min(width, METER_WIDTH - 1), 0, min(width, METER_WIDTH - 1), METER_HEIGHT)
		self.save_state()

	def update_highlight(self, speaking):
		"""Highlight the word Copilot is saying now (speaking.json, written by Speak-InPill.ps1) as the canvas selection."""
		item = self.last_bot_item
		if item is None or not self.highlight_word:
			return
		active = (speaking.get("text") == self.last_bot_string and not speaking.get("done") and age_seconds(speaking.get("utc")) < 4)
		state = (speaking.get("pos"), speaking.get("len")) if active else None
		if state == self.highlight_state:
			return
		self.highlight_state = state
		self.canvas.select_clear()
		if state and state[1]:
			self.canvas.select_from(item, state[0])
			self.canvas.select_to(item, state[0] + state[1] - 1)

	def rebuild(self, turns, hint, pending):
		"""Draw the finished cards of the page. When cards were only appended, the existing ones are left alone."""
		turns = turns[-MAX_TURNS:]
		total = len(turns)
		if self.page_end is not None and self.page_end >= total:
			self.page_end = None  # past the last page: back to the live view
			self.offset = None
			self.frozen_order = None
		if self.page_end is not None:  # reading an earlier page: nothing new is drawn until the person pages forward
			self.offset = max(0, self.page_end - self.visible_cards)
			turns = turns[self.offset:self.page_end]
			pending = False
		else:
			if self.offset is None or total < self.offset or total - self.offset > self.drawn_limit:
				self.offset = max(0, total - self.visible_cards)  # a new card is appended without redrawing; the window is trimmed only now and then
				self.drawn_limit = 2 * self.visible_cards
				self.full_rebuild = True
			turns = turns[self.offset:]
		shown = [(turn["role"], turn["text"], bool(turn.get("queued")), bool(turn.get("cancelled")), item_order_key(turn)) for turn in turns]
		incremental = not self.full_rebuild and self.hint_item is None and len(shown) >= len(self.rendered) and shown[:len(self.rendered)] == self.rendered
		self.full_rebuild = False
		canvas = self.canvas
		canvas.delete("tail")
		self.tail_key = None
		if incremental:
			for turn in turns[len(self.rendered):]:
				self.cards_h = self.add_turn(turn, self.cards_h)
		else:
			canvas.delete("all")
			self.copy_cards = []
			canvas.select_clear()
			self.think_item = self.live_item = self.hint_item = self.last_bot_item = None
			self.highlight_state = None
			self.last_day = None
			y = 3
			if self.offset:  # older cards exist: a button at the top shows the previous page
				y += self.draw_button("\u25b2  Show %d earlier cards" % min(self.visible_cards, self.offset), self.show_older, y) + self.gap

			for turn in turns:
				y = self.add_turn(turn, y)
			if self.page_end is not None:  # reading an earlier page: a button at the bottom shows the next one
				left = total - self.page_end
				text = "\u25bc  Show %d newer cards" % self.visible_cards if left > self.visible_cards else "\u25bc  Back to the latest cards"
				y += self.draw_button(text, self.show_newer, y) + self.gap

			if not any(item[0] != "marker" for item in shown) and hint and not pending:
				self.hint_item = canvas.create_text(4, y, anchor="nw", text=hint, fill=MUTED, font=self.f_body)
				y += self.f_body.metrics("linespace") + 8
			self.cards_h = y
		self.rendered = shown

	def sync_tail(self, pending, live_text):
		"""The Thinking/Working card and the card of the sentence being spoken sit below the finished cards; redrawn only when they change."""
		paged = self.page_end is not None
		show_busy = pending and not paged
		live_shown = live_text if (live_text and not paged) else ""
		key = (show_busy, self.busy_word, live_shown, self.cards_h)
		if key == self.tail_key:
			return False
		self.tail_key = key
		self.canvas.delete("tail")
		self.think_item = self.live_item = None
		y = self.cards_h
		if show_busy:
			self.think_item, height = self.draw_card("bot", self.busy_word + "...", y, working=self.busy_word == "Working", tags=("tail",))
			y += height + self.gap
		if live_shown:
			self.live_item, height = self.draw_card("user", live_shown, y, live=True, tags=("tail",))
			y += height + self.gap
		self.content_h = y
		return True

	def log_error(self):
		try:
			with open(os.path.join(self.folder, "pill-error.log"), "a", encoding="utf-8") as handle:
				handle.write(datetime.now().isoformat() + "\n" + traceback.format_exc() + "\n")
		except OSError:
			pass

	def tick(self):
		"""Run one update and schedule the next; an error is logged to pill-error.log and never stops the pill."""
		try:
			keep_going = self.tick_body()
		except Exception:
			self.log_error()
			keep_going = True
		if keep_going is not False:
			try:
				self.root.after(150, self.tick)
			except tk.TclError:
				pass

	def session_markers(self):
		"""Divider cards from sessions.jsonl (written by Start-LiveChat.ps1 and Stop-LiveChat.ps1)."""
		markers, started = [], {}
		for row in read_jsonl(os.path.join(self.folder, "sessions.jsonl")):
			utc, name = row.get("utc", ""), row.get("id", "")
			if row.get("event") == "started":
				started[name] = utc
				markers.append({"role": "marker", "utc": utc, "text": "Live chat started  " + name})
			elif row.get("event") == "ended":
				begin, end = local_stamp(started.get(name, "")), local_stamp(utc)
				length = "  " + "%d min" % round((end - begin).total_seconds() / 60) if begin is not None and end is not None else ""
				markers.append({"role": "marker", "utc": utc, "text": "Live chat ended  %s%s  (%s sentences, %s cards)" % (name, length, row.get("userSentences", "?"), row.get("agentCards", "?"))})
		return markers

	def stop_usage_animation(self):
		job = getattr(self, "usage_job", None)
		if job is not None:
			self.root.after_cancel(job)
			self.usage_job = None

	def draw_usage(self, now):
		self.usage.advance(now)
		if self.collapsed or self.usage.snapshot.state not in ("available", "stale") or self.usage.shown is None:
			self.usage_row.pack_forget()
			self.stop_usage_animation()
			return
		if not self.usage_row.winfo_manager():
			self.usage_row.pack(fill="x", padx=14, pady=(0, 5), before=self.body)
		text = self.usage.label()
		if self.usage_note:
			text += " - " + self.usage_note
		if text != self.usage_text:
			self.usage_text = text
			self.usage_label.config(text=text, fg=BLUE if self.usage.snapshot.state == "available" else MUTED)
		x, y, strength = self.usage.jitter(now)
		points = (14, 2, 5, 14, 12, 14, 9, 24, 21, 11, 14, 11)
		self.usage_bolt.coords(self.usage_bolt_item, *(value + (x if index % 2 == 0 else y) for index, value in enumerate(points)))
		colour = BLUE if self.usage.snapshot.state == "available" else MUTED
		self.usage_bolt.itemconfig(self.usage_bolt_item, fill=FG if strength > 0 else colour)

	def animate_usage(self):
		self.usage_job = None
		if self.closing or self.collapsed:
			return
		self.draw_usage(time.monotonic())
		if self.usage.started is not None:
			self.usage_job = self.root.after(40, self.animate_usage)

	def update_usage(self):
		if self.closing:
			return
		now = time.monotonic()
		if now >= self.usage_next_poll:
			self.usage_next_poll = now + 0.5
			snapshot = self.usage_reader.snapshot()
			self.usage.accept(snapshot, now, self.usage_animations and not self.collapsed)
		self.draw_usage(now)
		if self.usage.started is not None and self.usage_job is None and not self.collapsed:
			self.usage_job = self.root.after(40, self.animate_usage)

	def tick_body(self):
		self.update_usage()
		status = read_json(os.path.join(self.folder, "status.json"))
		failure = listener_failure(status, age_seconds(status.get("updatedUtc")))
		if failure:
			status = dict(status)
			status["state"], status["detail"] = failure
		users = []
		occurrences = {}
		for row in read_jsonl(os.path.join(self.folder, "user_turns.jsonl")):
			value = row.get("utc", "")
			utc = "" if value is None else str(value)
			occurrences[utc] = occurrences.get(utc, 0) + 1
			users.append({"role": "user", "utc": utc, "text": row.get("text", ""), "turnId": "%s#%d" % (utc, occurrences[utc])})
		bots = [{"role": "bot", "utc": row.get("utc", ""), "text": row.get("text", ""), "progress": bool(row.get("progress")), "auto": bool(row.get("auto"))} for row in read_jsonl(os.path.join(self.folder, "assistant_turns.jsonl"))]
		turns = [turn for turn in sorted(users + bots, key=lambda turn: turn["utc"]) if turn["utc"] > self.hidden_before]
		items = turns + [marker for marker in self.session_markers() if marker["utc"] > self.hidden_before]  # display projection preserves transcript rows and session chronology
		if status.get("state") == "checking" and status.get("detail"):
			items.append({"role": "bot", "utc": status.get("updatedUtc", ""), "text": "Setup: " + status["detail"], "_status": True})
		if status.get("state") in LISTENER_PROBLEM_STATES and status.get("detail"):
			items.append({"role": "bot", "utc": status.get("updatedUtc", ""), "text": "Problem: " + status["detail"], "_status": True, "problem": True})
		handled = read_text(os.path.join(self.folder, "handled.txt"))  # written by Wait-UserTurn.ps1: the last sentence the agent has picked up
		cancelled = set(read_text(os.path.join(self.folder, "cancelled.txt")).split())  # sentences the person cancelled with the x
		queued_count = 0
		for turn in turns:
			if turn["role"] == "user" and turn["utc"] in cancelled:
				turn["cancelled"] = True
			elif turn["role"] == "user" and handled and turn["utc"] > handled:
				turn["queued"] = True
				queued_count += 1
		pickup_events = read_jsonl(os.path.join(self.folder, "picked-up.jsonl"))
		items = order_items_for_display(items, pickup_events, self.frozen_order if self.page_end is not None else None)
		self.display_items = items
		live_text = read_text(os.path.join(self.folder, "live.txt"))

		state = status.get("state", "no status")
		stale = age_seconds(status.get("updatedUtc")) > 4
		if state in LISTENER_PROBLEM_STATES:
			self.speak_terminal_notice(state, status)
		final_turns = [turn for turn in turns if not turn.get("progress") and not turn.get("cancelled")]  # a progress update does not end the thinking state; a cancelled sentence is not pending
		pending = bool(final_turns) and final_turns[-1]["role"] == "user"
		agent_cards = [turn for turn in turns if turn["role"] == "bot" and not turn.get("auto")]  # the automatic "noted" says nothing about the agent
		working = pending and bool(agent_cards) and bool(agent_cards[-1].get("progress"))  # a progress update was given, so the agent is working, not just thinking
		self.busy_word = "Working" if working else "Thinking"
		silent = float(status.get("silentSeconds") or 0.0)
		self.stopped = state in LISTENER_PROBLEM_STATES or state == "stopped"
		self.update_buttons()
		away = None
		if state == "checking":
			colour, label = AMBER, "Checking setup..."
		elif state == "listening" and not stale and os.path.exists(self.flag_path("mic-muted.flag")):
			colour, label = RED, "Mic muted"
		elif state == "listening" and not stale:
			if pending:
				colour, label = (PURPLE, "Working...") if working else (BLUE, "Thinking...")
			elif live_text and silent >= 0.6:
				colour, label = AMBER, "Heard you, finishing..."
			else:
				colour, label = GREEN, "Listening"
			away = agent_away_text(self.folder, status, bool(bots) and bots[-1]["auto"])
			if away:
				if queued_count:  # nobody is picking this up, so do not look busy
					colour, label = AMBER, "Not picked up \u00b7 %s" % away
				elif pending:
					label = "%s \u00b7 %s" % (label.rstrip("."), away)
				else:
					colour, label = AMBER, "Mic on \u00b7 %s" % away
		elif pending and not stale and state in ("loading-model", "no-audio"):  # the agent's state matters more than the listener reloading its model
			colour, label = (PURPLE, "Working...") if working else (BLUE, "Thinking...")
		elif state == "loading-model":
			colour, label = AMBER, "Loading speech model..."
		elif state == "no-audio":
			colour, label = AMBER, "No audio, reconnecting..."
		elif state in LISTENER_PROBLEM_STATES:
			colour, label = RED, {"idle-timeout": "Idle timeout", "duration-limit": "Duration limit", "worker-failed": "Worker failed", "listener-failed": "Listener failed", "setup-problem": "Setup needed"}.get(state, "Listener failed")
		elif state == "stopped":
			colour, label = RED, "Stopped"
		elif stale and state in ACTIVE_LISTENER_STATES:
			colour, label = RED, "Listener not responding"
		else:
			colour, label = AMBER, "Starting"
		if self.close_error:
			colour, label = RED, self.close_error
		self.dot.itemconfig(self.dot_item, fill=colour)
		if queued_count and not away:  # no room for both; the waiting cards are tagged themselves
			label += "  (%d waiting)" % queued_count
		if self.collapsed:  # minimized: say how many messages arrived since it was collapsed
			if self.seen_turns is None:
				self.seen_turns = len(turns)
			if len(turns) > self.seen_turns:
				label += "  (%d new)" % (len(turns) - self.seen_turns)
		else:
			self.seen_turns = None
		self.state.config(text=label)
		peak = float(status.get("peak") or 0.0)
		mic_muted = os.path.exists(self.flag_path("mic-muted.flag"))
		self.mic_level.coords(self.mic_level.bar, 0, 2, 0 if mic_muted else min(1.0, peak * 4) * METER_WIDTH, METER_HEIGHT - 2)
		self.mic_level.itemconfig(self.mic_level.bar, fill=self.colors["mic_bar"] if peak > 0.02 else MUTED)

		at_bottom = self.canvas.yview()[1] >= 0.98  # follow new messages unless the user scrolled up
		signature = (len(items), items[-1]["text"] if items else "", item_order_signature(items), colour == GREEN, pending, working, queued_count)
		if signature != self.signature:
			self.signature = signature
			self.rebuild(items, "Say something. I am listening." if colour == GREEN else "", pending)
			if self.page_end is not None:
				at_bottom = False  # while reading an earlier page the view stays where it is
		self.sync_tail(pending and not (away and queued_count), live_text)
		speaking = read_json(os.path.join(self.folder, "speaking.json"))
		self.update_highlight(speaking)
		self.update_voice_level(speaking)
		if self.think_item is not None:
			self.canvas.itemconfig(self.think_item, text=self.busy_word + "." * (1 + int(time.time() * 2.5) % 3))
		self.fit()
		self.keep_top = False
		region = (0, 0, self.canvas_w, max(1, self.content_h))
		if region != self.last_region:  # reconfigure only when the content size changed
			self.last_region = region
			self.canvas.configure(scrollregion=region)
		if self.content_h <= int(self.canvas.cget("height")):
			self.canvas.yview_moveto(0)  # everything fits: show it from the top
		elif at_bottom:
			self.canvas.yview_moveto(1.0)
		if self.scroll_to is not None:
			self.canvas.yview_moveto(self.scroll_to)
			self.scroll_to = None

		if state == "stopped":
			self.stopped_since = self.stopped_since or datetime.now()
			if self.close_after_stop and (datetime.now() - self.stopped_since).total_seconds() > self.close_after_stop:
				self.close_and_stop()
				return not self.closing
		else:
			self.stopped_since = None
		return True


def main():
	try:
		ctypes.windll.shcore.SetProcessDpiAwareness(1)
	except (AttributeError, OSError):
		pass
	parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	parser.add_argument("--dir", default=os.path.join(os.path.expanduser("~"), ".copilot", "live-chat"), help="folder with status.json and the conversation files")
	parser.add_argument("--close-after-stop", type=int, default=0, help="close this many seconds after the listener stops (0 = stay open)")
	args = parser.parse_args()
	mutex = ctypes.windll.kernel32.CreateMutexW(None, False, "Global\\LiveChatPill")  # one window per machine; Windows releases it when this process ends
	if ctypes.windll.kernel32.GetLastError() == 183:  # ERROR_ALREADY_EXISTS
		return 4
	Pill(args.dir, args.close_after_stop).root.mainloop()
	return 0


if __name__ == "__main__":
	sys.exit(main())
