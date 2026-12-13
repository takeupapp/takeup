# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# dmgbuild settings for the Mac release's disk image (Tools/release-mac.sh). The app's path comes
# in as -D app=…, and paths are from the project folder. Positions are the icons' centres, in
# points from the window's top left, and line up with the arrow in background.png.
import os.path

app = defines["app"]

format = "UDZO"
filesystem = "HFS+"
files = [app]
hide_extensions = [os.path.basename(app)]
symlinks = {"Applications": "/Applications"}
# The mounted disk shows Takeup's icon rather than a generic drive.
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")
# background.png and background@2x.png, for Retina screens.
background = "Tools/dmg/background.png"
icon_size = 128
text_size = 13
icon_locations = {
    os.path.basename(app): (180, 190),
    "Applications": (460, 190),
}
window_rect = ((200, 120), (640, 400))
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
