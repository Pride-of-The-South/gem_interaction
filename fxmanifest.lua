fx_version 'cerulean'
game 'gta5'

name 'gem_interaction'
author 'GoPostal / GEM Dev'
description 'GTA 6-style 0-latency GPU-locked 3D bone & prop world interaction system with full exports for vehicles, robberies, and jobs'
version '1.2.0'

files {
    'assets/circle_o.png',
    'assets/key_circle.png',
    'assets/pill_left.png',
    'assets/pill_mid.png',
    'assets/pill_right.png',
    'assets/ring_track.png',
    'assets/ring_seg.png',
    'assets/warn_red.png',
}

shared_scripts {
    'config.lua',
}

client_scripts {
    'client/main.lua',
    'client/vehicles.lua',
    'client/ewe_inventory.lua',
}
