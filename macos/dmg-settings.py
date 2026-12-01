"""Finder layout for the A Console distribution disk image."""

files = [defines["installer"], defines["repository"]]
icon_locations = {
    "安装 A Console.app": (180, 151),
    "GitHub Repository": (405, 151),
}
window_rect = ((160, 160), (578, 389))
grid_spacing = 64
icon_size = 56
text_size = 13
show_status_bar = False
show_toolbar = False
show_sidebar = False
format = "UDZO"
