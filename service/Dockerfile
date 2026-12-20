FROM python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg curl unzip smbclient mkvtoolnix && curl -fsSL https://deno.land/install.sh | DENO_INSTALL=/usr/local sh && rm -rf /var/lib/apt/lists/*
RUN pip install --no-cache-dir flask yt-dlp mutagen spotdl playwright && playwright install --with-deps chromium
RUN pip install --no-cache-dir pytest
# yt-dlp siempre al día al reconstruir: si sale versión nueva cambia este
# archivo y Docker no reutiliza la capa vieja (YouTube da 403 a versiones viejas).
ADD https://pypi.org/pypi/yt-dlp/json /tmp/yt-dlp-version.json
RUN pip install --no-cache-dir -U yt-dlp
COPY app.py /app.py
# Tests dentro de la imagen: autoupdate.sh los pasa antes de instalar.
COPY tests /tests
# yt-dlp ya NO se actualiza a ciegas al arrancar: lo hace el propio servicio
# (hilo diario con copia de la versión anterior, prueba --simulate y vuelta
# atrás si falla; ver /api/ytdlp/status y service/README.md).
CMD ["python", "/app.py"]
