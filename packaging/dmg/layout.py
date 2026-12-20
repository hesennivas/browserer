"""Regenerate Finder metadata only when changing the layout.

Use ds-store==1.3.1 and mac-alias==2.2.2 in a local virtual environment.
The release build copies the result so CI needs neither Python nor Finder.
"""

from datetime import datetime, timezone
from pathlib import Path

from ds_store import DSStore
from mac_alias import Alias, TargetInfo, VolumeInfo

# Resolve the background by path on the mounted volume. A build machine's
# file IDs and timestamps would be invalid on subsequent disk images.
epoch = datetime(1904, 1, 1, tzinfo=timezone.utc)
volume = VolumeInfo(b"browserer", epoch, b"H+", 0, 0, bytes(2), posix_path=b"/Volumes/browserer")
target = TargetInfo(
    0, b".background.tiff", 2, 0xFFFFFFFF, epoch, bytes(4), bytes(4),
    folder_name=b"browserer", carbon_path=b"browserer:.background.tiff",
    posix_path=b"/.background.tiff", levels_from=1, levels_to=1,
)

with DSStore.open(str(Path(__file__).with_name("FinderLayout")), "w+") as store:
    store["."]["vSrn"] = ("long", 1)
    store["."]["icvl"] = ("type", "icnv")
    store["."]["bwsp"] = dict(
        WindowBounds="{{200, 200}, {810, 422}}",
        ShowStatusBar=False, ContainerShowSidebar=False, PreviewPaneVisibility=False,
        SidebarWidth=0, ShowTabView=False, ShowToolbar=False, ShowPathbar=False, ShowSidebar=False,
    )
    store["."]["icvp"] = dict(
        viewOptionsVersion=1, backgroundType=2,
        backgroundImageAlias=Alias(volume=volume, target=target).to_bytes(),
        backgroundColorRed=0.0, backgroundColorGreen=0.0, backgroundColorBlue=0.0,
        gridOffsetX=0.0, gridOffsetY=0.0, gridSpacing=100.0, arrangeBy="none",
        showIconPreview=False, showItemInfo=False, labelOnBottom=True,
        textSize=12.0, iconSize=96.0, scrollPositionX=0.0, scrollPositionY=0.0,
    )
    # Centers of columns 2 and 6 in row 2 of the 90 x 72 point grid.
    store["Browserer.app"]["Iloc"] = (225, 180)
    store["Applications"]["Iloc"] = (585, 180)
