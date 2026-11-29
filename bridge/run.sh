#!/usr/bin/with-contenv bashio
# Fill in the broker details from the Home Assistant MQTT service when the options are left empty.
if ! bashio::config.has_value 'ha_mqtt_host' && bashio::services.available "mqtt"; then
  export HA_MQTT_HOST="$(bashio::services mqtt 'host')"
  export HA_MQTT_PORT="$(bashio::services mqtt 'port')"
  export HA_MQTT_USER="$(bashio::services mqtt 'username')"
  export HA_MQTT_PASSWORD="$(bashio::services mqtt 'password')"
  bashio::log.info "Using the Home Assistant MQTT service at ${HA_MQTT_HOST}"
fi
exec python3 -u /aroma_bridge.py
