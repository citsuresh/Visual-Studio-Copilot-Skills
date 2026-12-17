#!/usr/bin/env python
"""Floating chat-style pill for the live conversation written by live_transcribe.py and Speak-InPill.ps1.

Cards, newest at the bottom: your speech (green, right), Copilot's speech (blue, left), and a dim card for the
sentence you are saying right now. Always on top, never takes keyboard focus, semi-transparent.
  - Drag with the left mouse button to move it.
  - Right-click: Stop listening (creates stop.flag), Clear conversation, Close pill.
Reads status.json, user_turns.jsonl, assistant_turns.jsonl and live.txt from the same folder (or --dir).
"""
import argparse
import ctypes
import json
import os
import signal
import sys
import time
import tkinter as tk
import tkinter.font as tkfont
import traceback
from datetime import datetime, timezone

BG = "#1b1f2a"
FG = "#f2f4f8"
MUTED = "#8b93a7"
GREEN = "#3ddc84"
AMBER = "#ffb020"
RED = "#ff5a5f"
BLUE = "#4da3ff"
PURPLE = "#b48cff"  # Working: a long task is running after a progress update
USER_CARD, USER_TEXT = "#21402d", "#d9f7e1"
BOT_CARD, BOT_TEXT = "#1f3856", "#dcecff"
WORK_CARD, WORK_TEXT = "#35265a", "#e6d9ff"  # the Working card
LIVE_CARD = "#1b2f24"
DEFAULT_WIDTH = 640
MIN_WIDTH, MAX_WIDTH = 380, 1300
DEFAULT_CARDS_MAX = 520   # height of the card area before it scrolls; changed by the resize grip
MIN_CARDS, MAX_CARDS = 120, 900
MAX_HEIGHT = 720
MAX_CARD_CHARS = 600
MAX_TURNS = 100
VISIBLE_CARDS = 20  # only the most recent cards are drawn (each card is a real window, and many of them make scrolling flicker); older ones stay in the files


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


def age_seconds(utc_text):
	try:
		moment = datetime.strptime(utc_text, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc)
		return (datetime.now(timezone.utc) - moment).total_seconds()
	except (TypeError, ValueError):
		return 1e9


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
		saved = load_settings(folder)
		self.width = min(max(saved["width"], MIN_WIDTH), MAX_WIDTH) if isinstance(saved.get("width"), int) else DEFAULT_WIDTH
		self.cards_max = min(max(saved["cards_max"], MIN_CARDS), MAX_CARDS) if isinstance(saved.get("cards_max"), int) else DEFAULT_CARDS_MAX
		self.char_px = 9.0  # replaced by the measured width of "0" in the card font once the window exists
		self.set_metrics()
		self.fixed_height = bool(saved.get("fixed_height"))  # true once the user has sized the window by hand
		self.resizing = False
		self.ghost = None
		self.rebuild_job = None
		self.full_rebuild = False
		self.offset = None  # index of the first turn that is drawn
		self.last_day = None
		self.scroll_to = None
		self.page_end = None  # None: the newest cards; otherwise the end (exclusive) of the earlier page being read
		self.drawn_limit = 2 * VISIBLE_CARDS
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
		self.signature = None
		self.think_label = None
		self.busy_word = "Thinking"
		self.last_region = None
		self.think_row = None
		self.hint_label = None
		self.rendered = []
		self.last_bot_text = None
		self.last_bot_string = ""
		self.highlight_state = None
		self.live_row = None
		self.live_label = None
		self.root = tk.Tk()
		root = self.root
		self.char_px = tkfont.Font(family="Segoe UI", size=13).measure("0")  # Tk sizes text widgets in units of this width; it grows on scaled displays
		self.set_metrics()
		root.title("Live conversation")
		root.overrideredirect(True)
		root.attributes("-topmost", True)
		root.attributes("-alpha", 0.95)
		root.configure(bg=BG)

		self.top = tk.Frame(root, bg=BG)
		self.top.pack(fill="x", padx=14, pady=(10, 4))
		self.dot = tk.Canvas(self.top, width=14, height=14, bg=BG, highlightthickness=0)
		self.dot.pack(side="left")
		self.dot_item = self.dot.create_oval(2, 2, 12, 12, fill=AMBER, outline="")
		self.state = tk.Label(self.top, text="Starting", bg=BG, fg=FG, font=("Segoe UI Semibold", 11))
		self.state.pack(side="left", padx=(8, 0))
		self.close_btn = tk.Canvas(self.top, width=28, height=28, bg=BG, highlightthickness=0, cursor="hand2")
		self.close_btn.pack(side="right", padx=(10, 0))
		self.close_btn.create_oval(1, 1, 27, 27, fill="#2d3446", outline="#46506a")
		self.close_btn.create_line(9, 9, 19, 19, fill=FG, width=2)
		self.close_btn.create_line(19, 9, 9, 19, fill=FG, width=2)
		self.close_btn.bind("<Button-1>", lambda event: (self.close_and_stop(), "break")[1])
		self.level = tk.Canvas(self.top, width=110, height=8, bg="#2d3446", highlightthickness=0)
		self.level.pack(side="right")
		self.level_item = self.level.create_rectangle(0, 0, 0, 8, fill=GREEN, outline="")
		self.buttons = [self.close_btn]
		for attribute, flag in (("voice_btn", "voice-muted.flag"), ("mic_btn", "mic-muted.flag")):
			button = tk.Canvas(self.top, width=32, height=32, bg=BG, highlightthickness=0, cursor="hand2")
			button.pack(side="right", padx=(0, 8))
			button.bind("<Button-1>", lambda event, name=flag: (self.toggle_flag(name), "break")[1])
			setattr(self, attribute, button)
			self.buttons.append(button)

		self.body = tk.Frame(root, bg=BG)
		self.body.pack(fill="x", padx=12, pady=(0, 10))
		self.canvas = tk.Canvas(self.body, bg=BG, highlightthickness=0, height=40, width=self.canvas_w)
		self.scrollbar = tk.Scrollbar(self.body, orient="vertical", command=self.canvas.yview, width=12)
		self.canvas.configure(yscrollcommand=self.scrollbar.set)
		self.canvas.pack(side="left")
		self.scrollbar_shown = False
		self.cards = tk.Frame(self.canvas, bg=BG)
		self.cards_window = self.canvas.create_window((0, 0), window=self.cards, anchor="nw", width=self.canvas_w)
		self.cards.bind("<Configure>", lambda event: self.canvas.configure(scrollregion=self.canvas.bbox("all")))

		self.menu = tk.Menu(root, tearoff=0)
		self.menu.add_command(label="Stop listening", command=self.stop_listening)
		self.menu.add_command(label="Clear conversation", command=self.clear_conversation)
		self.menu.add_command(label="Auto height", command=self.auto_height)
		self.menu.add_command(label="Close pill only", command=self.close_pill)
		self.menu.add_command(label="Close pill and stop listening", command=self.close_and_stop)
		self.bind_all_children(root)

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
		screen_w, screen_h = root.winfo_screenwidth(), root.winfo_screenheight()
		x, y = (screen_w - self.width) // 2, screen_h - root.winfo_reqheight() - 90
		if isinstance(saved.get("x"), int) and isinstance(saved.get("bottom"), int):  # same place as when it was last closed
			x = min(max(0, saved["x"]), max(0, screen_w - 120))
			y = min(max(0, saved["bottom"] - root.winfo_reqheight()), max(0, screen_h - 120))
		root.geometry("%dx%d+%d+%d" % (self.width, root.winfo_reqheight(), x, y))
		root.update()
		no_activate(root)
		self.tick()

	def set_metrics(self):
		"""Derive the card sizes from the window width."""
		self.canvas_w = self.width - 24 - 14
		self.card_wrap = max(180, self.width - 170)
		self.card_chars = max(20, int(self.card_wrap / self.char_px) - 1)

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
		self.canvas.itemconfigure(self.cards_window, width=self.canvas_w)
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
		height = self.root.winfo_height() + (cards - (cards0 if self.fixed_height else min(self.cards.winfo_reqheight(), cards0)))
		self.ghost.geometry("%dx%d+%d+%d" % (width, max(80, height), self.root.winfo_x(), self.root.winfo_y()))
		return "break"

	def auto_height(self):
		"""Go back to a height that follows the conversation."""
		self.fixed_height = False
		self.save_state()

	def rewrap(self):
		self.rebuild_job = None
		self.signature = None
		self.rendered = []
		self.hint_label = None
		self.full_rebuild = True  # cards must be redrawn with the new wrap width, not just appended

	def bind_all_children(self, widget):
		widget.bind("<MouseWheel>", self.on_wheel)
		if widget not in self.buttons and not getattr(widget, "is_button", False):  # buttons keep their own click handler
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
		save_settings(self.folder, {"x": self.root.winfo_x(), "bottom": self.root.winfo_y() + self.root.winfo_height(),
									"width": self.width, "cards_max": self.cards_max, "fixed_height": self.fixed_height,
									"mic_muted": os.path.exists(self.flag_path("mic-muted.flag")),
									"voice_muted": os.path.exists(self.flag_path("voice-muted.flag"))})

	def stop_speech(self):
		"""End the speech process that Speak-InPill.ps1 recorded in speaker.pid (the file exists only while it speaks)."""
		try:
			with open(self.flag_path("speaker.pid"), encoding="utf-8") as handle:
				os.kill(int(handle.read().strip()), signal.SIGTERM)
		except (OSError, ValueError):
			pass

	def close_pill(self):
		self.save_state()
		self.stop_speech()
		self.root.destroy()

	def close_and_stop(self):
		"""Stop the listener (only when its status is fresh, so a reused process id is never touched) and close the pill."""
		self.save_state()
		self.stop_speech()
		status = read_json(os.path.join(self.folder, "status.json"))
		if status.get("state") not in (None, "stopped") and age_seconds(status.get("updatedUtc")) < 10 and status.get("pid"):
			self.stop_listening()
			try:
				os.kill(int(status["pid"]), signal.SIGTERM)
				status["state"] = "stopped"
				with open(os.path.join(self.folder, "status.json"), "w", encoding="utf-8") as handle:
					json.dump(status, handle, indent=1)
			except (OSError, ValueError):
				pass
		self.root.destroy()

	def update_buttons(self):
		for button, name, draw in ((self.mic_btn, "mic-muted.flag", self.draw_mic), (self.voice_btn, "voice-muted.flag", self.draw_speaker)):
			muted = os.path.exists(self.flag_path(name))
			if getattr(button, "drawn_muted", None) == muted:
				continue
			button.drawn_muted = muted
			button.delete("all")
			button.create_oval(1, 1, 31, 31, fill=("#4a2326" if muted else "#25402f"), outline=("#a04048" if muted else "#2f6b47"))
			draw(button, "#ffb4b4" if muted else USER_TEXT)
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
		self.canvas.yview_scroll(int(-event.delta / 120) * 2, "units")

	def start_drag(self, event):
		self._dx, self._dy = event.x_root - self.root.winfo_x(), event.y_root - self.root.winfo_y()

	def drag(self, event):
		self.root.geometry("+%d+%d" % (event.x_root - self._dx, event.y_root - self._dy))

	def show_menu(self, event):
		self.menu.tk_popup(event.x_root, event.y_root)

	def stop_listening(self):
		try:
			open(os.path.join(self.folder, "stop.flag"), "w").close()
		except OSError:
			pass

	def clear_conversation(self):
		for name in ("user_turns.jsonl", "assistant_turns.jsonl", "live.txt"):
			try:
				open(os.path.join(self.folder, name), "w").close()
			except OSError:
				pass

	def fit(self):
		"""Size the card area to its content (up to MAX_CARDS_HEIGHT, then it scrolls) with hysteresis so it does not jitter."""
		self.root.update_idletasks()
		content = self.cards.winfo_reqheight()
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
			top = self.root.winfo_y() if self.resizing else max(0, bottom - needed)  # the grip drags the bottom-right corner; otherwise the bottom edge stays put
			self.root.geometry("%dx%d+%d+%d" % (self.width, needed, self.root.winfo_x(), top))

	def add_turn(self, turn, before=None):
		"""A finished card with its local time; a date line first when the day changes (or when the first card is not from today)."""
		stamp = local_stamp(turn.get("utc", ""))
		if stamp is not None:
			day = stamp.date()
			if day != self.last_day and (self.last_day is not None or day != datetime.now().astimezone().date()):
				separator = tk.Label(self.cards, text="%s, %d %s" % (stamp.strftime("%A"), stamp.day, stamp.strftime("%B %Y")), bg=BG, fg=MUTED, font=("Segoe UI", 9))
				if before is not None:
					separator.pack(pady=(6, 2), before=before)
				else:
					separator.pack(pady=(6, 2))
			self.last_day = day
		self.add_card(turn["role"], turn["text"], before=before, stamp=stamp)

	def add_card(self, role, text, live=False, plain=False, working=False, before=None, stamp=None):
		"""role: 'user' (right, green) or 'bot' (left, blue); working: the purple Working card; before: a row to insert above."""
		row = tk.Frame(self.cards, bg=BG)
		if before is not None:
			row.pack(fill="x", pady=3, before=before)
		else:
			row.pack(fill="x", pady=3)
		user = role == "user"
		card_bg = LIVE_CARD if live else (USER_CARD if user else (WORK_CARD if working else BOT_CARD))
		fg = (USER_TEXT if user else (WORK_TEXT if working else BOT_TEXT))
		card = tk.Frame(row, bg=card_bg, highlightthickness=1, highlightbackground=("#2f6b47" if user else ("#6a4fb0" if working else "#2f5f93")))
		card.pack(side="right" if user else "left")
		tag = ("You (speaking)" if live else "You") if user else "Copilot"
		if stamp is not None:
			tag += "   " + stamp.strftime("%I:%M %p").lstrip("0")
		tk.Label(card, text=tag, bg=card_bg, fg=MUTED, font=("Segoe UI", 8)).pack(anchor="w", padx=10, pady=(6, 0))
		shown = text if len(text) <= MAX_CARD_CHARS else "..." + text[-MAX_CARD_CHARS:]
		if user or plain:
			body = tk.Label(card, text=shown + (" ..." if live else ""), bg=card_bg, fg=fg, font=("Segoe UI", 13, "italic" if live else "normal"),
							justify="left", anchor="w", wraplength=self.card_wrap, width=(self.card_chars if live else 0))
			body.pack(anchor="w", padx=10, pady=(0, 7))
			return body
		body = tk.Text(card, wrap="word", width=self.card_chars, height=1, borderwidth=0, highlightthickness=0, padx=0, pady=0,
					   bg=card_bg, fg=fg, font=("Segoe UI", 13), cursor="arrow", takefocus=0)
		body.insert("1.0", shown)
		body.tag_configure("word", background="#ffd866", foreground="#1b1f2a")
		body.configure(state="disabled")
		body.pack(anchor="w", padx=10, pady=(0, 7))
		self.fit_text(body)
		body.bind("<Configure>", lambda _event, widget=body: self.grow_if_hidden(widget))
		self.last_bot_text, self.last_bot_string, self.highlight_state = body, text, None
		return body

	def fit_text(self, widget):
		"""Give a read-only text widget the height of its wrapped text, measured from the font so it does not depend on layout timing."""
		try:
			font = tkfont.Font(font=widget.cget("font"))
			width = widget.winfo_reqwidth()
			lines = 0
			for paragraph in widget.get("1.0", "end-1c").split("\n"):
				lines += 1
				current = ""
				for word in paragraph.split(" "):
					trial = word if not current else current + " " + word
					if font.measure(trial) <= width or not current:
						current = trial
					else:
						lines += 1
						current = word
			widget.configure(height=max(1, lines))
		except tk.TclError:
			pass

	def grow_if_hidden(self, widget):
		"""Safety net: once the widget is laid out, add a line while any text is still scrolled out of view."""
		try:
			if widget.winfo_ismapped() and widget.winfo_height() > 1 and widget.yview()[1] < 1.0:
				widget.configure(height=int(widget.cget("height")) + 1)
		except tk.TclError:
			pass

	def show_older(self):
		"""Go to the page before the one that is drawn."""
		if not self.offset:
			return
		self.page_end = self.offset
		self.scroll_to = 1.0  # continue reading from the newest card of that page
		self.full_rebuild = True
		self.signature = None

	def show_newer(self):
		"""Go to the next page; past the last one it returns to the live view."""
		if self.page_end is None:
			return
		self.page_end += VISIBLE_CARDS
		self.scroll_to = 0
		self.full_rebuild = True
		self.signature = None

	def page_button(self, text, command, pady):
		button = tk.Label(self.cards, text=text, bg="#2a3350", fg=BLUE, font=("Segoe UI", 10), cursor="hand2", pady=5)
		button.pack(fill="x", pady=pady)
		button.is_button = True
		button.bind("<Button-1>", lambda _event: command())

	def update_highlight(self, speaking):
		"""Highlight the word Copilot is saying now (speaking.json, written by Speak-InPill.ps1)."""
		widget = self.last_bot_text
		if widget is None:
			return
		active = (speaking.get("text") == self.last_bot_string and not speaking.get("done") and age_seconds(speaking.get("utc")) < 4)
		state = (speaking.get("pos"), speaking.get("len")) if active else None
		if state == self.highlight_state:
			return
		self.highlight_state = state
		widget.tag_remove("word", "1.0", "end")
		if state and state[1]:
			widget.tag_add("word", "1.0+%dc" % state[0], "1.0+%dc" % (state[0] + state[1]))

	def rebuild(self, turns, hint, pending):
		"""Update the finished cards. When cards were only appended, existing cards are left alone, so nothing redraws (no flicker)."""
		turns = turns[-MAX_TURNS:]
		total = len(turns)
		if self.page_end is not None and self.page_end >= total:
			self.page_end = None  # past the last page: back to the live view
			self.offset = None
		if self.page_end is not None:  # reading an earlier page: nothing new is drawn until the person pages forward
			self.offset = max(0, self.page_end - VISIBLE_CARDS)
			turns = turns[self.offset:self.page_end]
			pending = False
		else:
			if self.offset is None or total < self.offset or total - self.offset > self.drawn_limit:
				self.offset = max(0, total - VISIBLE_CARDS)  # a new card is appended without redrawing; the window is trimmed only now and then
				self.drawn_limit = 2 * VISIBLE_CARDS
				self.full_rebuild = True
			turns = turns[self.offset:]
		shown = [(turn["role"], turn["text"]) for turn in turns]
		incremental = not self.full_rebuild and self.hint_label is None and len(shown) >= len(self.rendered) and shown[:len(self.rendered)] == self.rendered
		self.full_rebuild = False
		if incremental:
			if self.live_row is not None:
				self.live_row.destroy()
				self.live_row = self.live_label = None
			if not pending and self.think_row is not None:
				self.think_row.destroy()
				self.think_row = self.think_label = None
			for turn in turns[len(self.rendered):]:
				self.add_turn(turn, before=self.think_row)  # above the Thinking/Working card, which stays where it is
		else:
			for child in self.cards.winfo_children():
				child.destroy()
			self.think_row = self.think_label = self.live_row = self.live_label = self.hint_label = None
			if self.offset:  # older cards exist: a button at the top shows the previous page
				self.page_button("\u25b2  Show %d earlier cards" % min(VISIBLE_CARDS, self.offset), self.show_older, (0, 6))
			self.last_day = None
			for turn in turns:
				self.add_turn(turn)
			if self.page_end is not None:  # reading an earlier page: a button at the bottom shows the next one
				left = total - self.page_end
				self.page_button("\u25bc  Show %d newer cards" % VISIBLE_CARDS if left > VISIBLE_CARDS else "\u25bc  Back to the latest cards", self.show_newer, (6, 0))
			if not shown and hint and not pending:
				self.hint_label = tk.Label(self.cards, text=hint, bg=BG, fg=MUTED, font=("Segoe UI", 13))
				self.hint_label.pack(anchor="w", padx=4, pady=4)
		self.rendered = shown
		if pending:
			if self.think_row is None:
				self.think_label = self.add_card("bot", self.busy_word + ".", plain=True, working=self.busy_word == "Working")
				self.think_row = self.think_label.master.master
			else:  # keep the same card and change its colour, so nothing is redrawn
				self.style_think()
		self.bind_all_children(self.cards)

	def style_think(self):
		working = self.busy_word == "Working"
		card = self.think_label.master
		bg = WORK_CARD if working else BOT_CARD
		card.configure(bg=bg, highlightbackground=("#6a4fb0" if working else "#2f5f93"))
		for child in card.winfo_children():
			child.configure(bg=bg)
		self.think_label.configure(fg=WORK_TEXT if working else BOT_TEXT)

	def sync_live(self, live_text):
		"""Show, update or remove the in-progress card without touching the other cards (no flicker)."""
		if not live_text or self.page_end is not None:
			if self.live_row is not None:
				self.live_row.destroy()
				self.live_row = None
				self.live_label = None
			return
		shown = (live_text if len(live_text) <= MAX_CARD_CHARS else "..." + live_text[-MAX_CARD_CHARS:]) + " ..."
		if self.live_row is None:
			self.live_label = self.add_card("user", live_text, live=True)
			self.live_row = self.live_label.master.master
			self.bind_all_children(self.live_row)
		elif self.live_label.cget("text") != shown:
			self.live_label.config(text=shown)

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

	def tick_body(self):
		status = read_json(os.path.join(self.folder, "status.json"))
		users = [{"role": "user", "utc": row.get("utc", ""), "text": row.get("text", "")} for row in read_jsonl(os.path.join(self.folder, "user_turns.jsonl"))]
		bots = [{"role": "bot", "utc": row.get("utc", ""), "text": row.get("text", ""), "progress": bool(row.get("progress"))} for row in read_jsonl(os.path.join(self.folder, "assistant_turns.jsonl"))]
		turns = sorted(users + bots, key=lambda turn: turn["utc"])
		live_text = read_text(os.path.join(self.folder, "live.txt"))

		state = status.get("state", "no status")
		stale = age_seconds(status.get("updatedUtc")) > 4
		final_turns = [turn for turn in turns if not turn.get("progress")]  # a progress update does not end the thinking state
		pending = bool(final_turns) and final_turns[-1]["role"] == "user"
		working = pending and turns[-1]["role"] == "bot"  # a progress update was given, so the agent is working, not just thinking
		self.busy_word = "Working" if working else "Thinking"
		silent = float(status.get("silentSeconds") or 0.0)
		self.update_buttons()
		if state == "listening" and not stale and os.path.exists(self.flag_path("mic-muted.flag")):
			colour, label = RED, "Mic muted"
		elif state == "listening" and not stale:
			if pending:
				colour, label = (PURPLE, "Working...") if working else (BLUE, "Thinking...")
			elif live_text and silent >= 0.6:
				colour, label = AMBER, "Heard you, finishing..."
			else:
				colour, label = GREEN, "Listening"
		elif pending and not stale and state in ("loading-model", "no-audio"):  # the agent's state matters more than the listener reloading its model
			colour, label = (PURPLE, "Working...") if working else (BLUE, "Thinking...")
		elif state == "loading-model":
			colour, label = AMBER, "Loading speech model..."
		elif state == "no-audio":
			colour, label = AMBER, "No audio, reconnecting..."
		elif state in ("stopped", "worker-failed"):
			colour, label = RED, "Stopped" if state == "stopped" else "Worker failed"
		elif stale and state == "listening":
			colour, label = AMBER, "Waiting for the listener..."
		else:
			colour, label = AMBER, "Starting"
		self.dot.itemconfig(self.dot_item, fill=colour)
		self.state.config(text=label)
		peak = float(status.get("peak") or 0.0)
		self.level.coords(self.level_item, 0, 0, min(1.0, peak * 4) * 110, 8)
		self.level.itemconfig(self.level_item, fill=GREEN if peak > 0.02 else MUTED)

		at_bottom = self.canvas.yview()[1] >= 0.98  # follow new messages unless the user scrolled up
		signature = (len(turns), turns[-1]["text"] if turns else "", colour == GREEN, pending, working)
		if signature != self.signature:
			self.signature = signature
			self.rebuild(turns, "Say something. I am listening." if colour == GREEN else "", pending)
			at_bottom = self.page_end is None  # while reading an earlier page the view stays where it is
		self.sync_live(live_text)
		self.update_highlight(read_json(os.path.join(self.folder, "speaking.json")))
		if self.think_label is not None:
			self.think_label.config(text=self.busy_word + "." * (1 + int(time.time() * 2.5) % 3))
		self.fit()
		region = self.canvas.bbox("all")
		if region != self.last_region:  # reconfigure only when the content size changed
			self.last_region = region
			self.canvas.configure(scrollregion=region)
		if self.cards.winfo_reqheight() <= int(self.canvas.cget("height")):
			self.canvas.yview_moveto(0)  # everything fits: show it from the top
		elif at_bottom:
			self.canvas.yview_moveto(1.0)
		if self.scroll_to is not None:
			self.canvas.yview_moveto(self.scroll_to)
			self.scroll_to = None

		if state == "stopped":
			self.stopped_since = self.stopped_since or datetime.now()
			if self.close_after_stop and (datetime.now() - self.stopped_since).total_seconds() > self.close_after_stop:
				self.root.destroy()
				return False
		else:
			self.stopped_since = None
		return True


def main():
	try:
		ctypes.windll.shcore.SetProcessDpiAwareness(1)
	except (AttributeError, OSError):
		pass
	parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	parser.add_argument("--dir", default=os.path.join(os.path.expanduser("~"), ".copilot", "live-chat"), help="folder with status.json and the conversation files (default: %USERPROFILE%\\.copilot\\live-chat)")
	parser.add_argument("--close-after-stop", type=int, default=0, help="close this many seconds after the listener stops (0 = stay open)")
	args = parser.parse_args()
	Pill(args.dir, args.close_after_stop).root.mainloop()
	return 0


if __name__ == "__main__":
	sys.exit(main())
