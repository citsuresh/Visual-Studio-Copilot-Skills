"""A taskbar button for the pill, which is borderless and never takes focus.

A separate minimized window holds the button. Clicking it brings the pill forward without giving it focus;
an unpinned pill goes back behind as soon as another window is chosen.
"""
import ctypes
import os
import sys
import tkinter as tk
from ctypes import wintypes

APP_ID = "Copilot.LiveChat"
TITLE = "Live chat"
GWL_EXSTYLE, GW_HWNDNEXT = -20, 2
SW_MINIMIZE, SW_SHOWMINNOACTIVE = 6, 7
HWND_TOPMOST, HWND_NOTOPMOST = -1, -2
KEEP_PLACE = 0x0001 | 0x0002 | 0x0010  # NOSIZE | NOMOVE | NOACTIVATE
POLL_MS = 150


def set_app_identity():
	"""Keep the button apart from other Python applications in the taskbar; call before the first window."""
	if sys.platform == "win32":
		ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID(APP_ID)


def _user32():
	user32 = ctypes.WinDLL("user32")  # a private instance, so these signatures do not affect other callers
	user32.GetParent.argtypes = [wintypes.HWND]
	user32.GetParent.restype = user32.GetForegroundWindow.restype = user32.GetWindow.restype = wintypes.HWND
	user32.GetWindow.argtypes = [wintypes.HWND, wintypes.UINT]
	user32.IsIconic.argtypes = [wintypes.HWND]
	user32.ShowWindow.argtypes = [wintypes.HWND, ctypes.c_int]
	user32.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND] + [ctypes.c_int] * 4 + [wintypes.UINT]
	user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
	return user32


class TaskbarButton:
	def __init__(self, root, icons, is_pinned, on_close, on_error):
		self.root, self.is_pinned, self.on_error = root, is_pinned, on_error
		self.user32 = _user32()
		self.held_over = None  # the window that had the focus when the unpinned pill was raised
		self.window = tk.Toplevel(root)
		self.window.withdraw()
		self.window.title(TITLE)
		self.window.iconphoto(False, *icons)
		self.window.geometry("1x1+-32000+-32000")
		self.window.attributes("-alpha", 0.0)
		self.window.protocol("WM_DELETE_WINDOW", on_close)
		self.window.update_idletasks()
		self.handle = int(self.window.wm_frame(), 16)
		# Shown minimized and not activated, so starting live chat does not take the focus.
		self.user32.ShowWindow(self.handle, SW_SHOWMINNOACTIVE)
		self.job = root.after(POLL_MS, self.watch)
		self.window.bind("<Destroy>", lambda event: root.after_cancel(self.job))

	def pill_handle(self):
		return self.user32.GetParent(self.root.winfo_id()) or self.root.winfo_id()

	def watch(self):
		try:
			if not self.user32.IsIconic(self.handle):  # a click on the taskbar button restored the window
				# Minimize first: it hands the focus back and brings that window up, so the pill is raised after it.
				self.user32.ShowWindow(self.handle, SW_MINIMIZE)
				self.root.after(POLL_MS, self.raise_pill)
			else:
				self.release_pill()
		except (tk.TclError, OSError):
			self.on_error()
		self.job = self.root.after(POLL_MS, self.watch)

	def raise_pill(self):
		self.held_over = None if self.is_pinned() else self.user32.GetForegroundWindow()
		self.user32.SetWindowPos(self.pill_handle(), HWND_TOPMOST, 0, 0, 0, 0, KEEP_PLACE)

	def release_pill(self):
		if not self.held_over:
			return
		if self.is_pinned():
			self.held_over = None
			return
		current = self.user32.GetForegroundWindow()
		if not current or current == self.held_over:
			return
		process = wintypes.DWORD()
		self.user32.GetWindowThreadProcessId(current, ctypes.byref(process))
		if process.value == os.getpid():  # the pill's own menu
			return
		self.held_over = None
		pill = self.pill_handle()
		self.user32.SetWindowPos(pill, HWND_NOTOPMOST, 0, 0, 0, 0, KEEP_PLACE)
		self.user32.SetWindowPos(pill, current, 0, 0, 0, 0, KEEP_PLACE)  # behind the window just chosen

	def forget(self):
		"""The pin was toggled, so the raised state no longer applies."""
		self.held_over = None
