ARG BUILD_FROM
FROM $BUILD_FROM
RUN pip3 install --no-cache-dir paho-mqtt==2.1.0
COPY aroma_bus.py aroma_bridge.py run.sh /
RUN chmod a+x /run.sh
CMD ["/run.sh"]
