fx_version 'cerulean'
game 'gta5'

name 'battlepass'
description 'NYRA-I battlepass'
version '1.0.0'

dependencies {
    'ox_lib',
    'core',
    'shop',
    'callingcards',
}

shared_scripts {
    '@ox_lib/init.lua',
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server/main.lua',
}

client_scripts {
    '@core/client/init.lua',
    'client/sync.lua',
}

files {
    'config/**/*.lua',
}

lua54 'yes'
use_experimental_fxv2_oal 'yes'
