"""Finder layout, in points, for the drag-and-drop installer."""
format = "UDZO"
files = ["build/DevStretch.app"]
symlinks = {"Applications": "/Applications"}
icon = "DevStretch/Resources/DevStretch.icns"
background = "build/installer.png"
window_rect = ((160, 140), (600, 360))
icon_locations = {"DevStretch.app": (145, 193), "Applications": (455, 193)}
icon_size = 116
text_size = 14
