# SPDX-License-Identifier: GPL-3.0-or-later
# hyprdesk-media: libmpv on a layer-shell surface of an exact box (cards drawn by a shader).
# hyprdesk-card: the card under a kitty-hosted element, drawn once on the CPU (no GPU, no mpv).
#
#   meson setup media/build media && meson compile -C media/build
#
# bin/hyprdesk-media and bin/hyprdesk-card run the programs from media/build when they exist,
# else the ones in $PATH.

project(
  'hyprdesk-media',
  'c',
  version: '0.3.0',
  license: 'GPL-3.0-or-later',
  meson_version: '>= 0.60',
  default_options: ['c_std=gnu11', 'warning_level=2', 'buildtype=release'],
)

wl_client = dependency('wayland-client')
wl_egl = dependency('wayland-egl')
egl = dependency('egl')
mpv = dependency('mpv', version: '>= 2.1') # render API with MPV_RENDER_PARAM_WL_DISPLAY
wl_protocols = dependency('wayland-protocols', version: '>= 1.32') # cursor-shape-v1
m = meson.get_compiler('c').find_library('m', required: false)
scanner = find_program('wayland-scanner')

pdir = wl_protocols.get_variable('pkgdatadir')
xmls = [
  'protocol/wlr-layer-shell-unstable-v1.xml',
  pdir / 'stable/xdg-shell/xdg-shell.xml', # layer-shell refers to xdg_popup
  pdir / 'stable/viewporter/viewporter.xml',
  pdir / 'staging/fractional-scale/fractional-scale-v1.xml',
  pdir / 'staging/cursor-shape/cursor-shape-v1.xml',
  pdir / 'stable/tablet/tablet-v2.xml', # cursor-shape refers to zwp_tablet_tool_v2
]
gen_c = generator(
  scanner,
  output: '@BASENAME@-protocol.c',
  arguments: ['private-code', '@INPUT@', '@OUTPUT@'],
)
gen_h = generator(
  scanner,
  output: '@BASENAME@-client-protocol.h',
  arguments: ['client-header', '@INPUT@', '@OUTPUT@'],
)

protocols = [gen_c.process(xmls), gen_h.process(xmls)]

executable(
  'hyprdesk-media',
  'hyprdesk-media.c',
  protocols,
  dependencies: [wl_client, wl_egl, egl, mpv, m],
  install: true,
)

executable(
  'hyprdesk-card',
  'hyprdesk-card.c',
  protocols,
  dependencies: [wl_client, m],
  install: true,
)
