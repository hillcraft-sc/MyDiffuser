ARG BUILD_FROM
FROM $BUILD_FROM
RUN pip3 install --no-cache-dir paho-mqtt==2.1.0
# Optional: lets the bridge read the diffuser's details over Bluetooth. If it cannot be installed here the image still builds and the bridge runs without it.
RUN pip3 install --no-cache-dir bleak || echo "bleak could not be installed: the bridge will run without its own Bluetooth read"
COPY aroma_bus.py aroma_ble.py aroma_bridge.py run.sh /
RUN chmod a+x /run.sh
CMD ["/run.sh"]
