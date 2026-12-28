"""Adaptador de yt-dlp: red, archivos, unión con FFmpeg y utilidades del sistema."""
import base64
import functools
import hashlib
import html
import http.client
import json
import os
import re
import shutil
import struct
import subprocess
import sys
from collections.abc import Callable, Iterable, Iterator
from dataclasses import replace
from pathlib import Path
from urllib.parse import quote, unquote, urlencode, urlparse
from urllib.request import Request, urlopen

from .domain import (
    CODECS_SIN_PERDIDA,
    GUIONES,
    SPONSOR_CATEGORIES,
    AudioQuality,
    DownloadError,
    DownloadOptions,
    DownloadProgress,
    DownloadRequest,
    DownloadResult,
    MediaFormat,
    PlaybackSource,
    Playlist,
    SearchQuery,
    VideoInfo,
    parse_timestamp,
)

FALTAN_DEPENDENCIAS = "Faltan dependencias. Ejecuta: python -m pip install -e ."

#: Fallos del servidor que suelen desaparecer al repetir la peticion.
#:
#: «unexpected response» y «challenge» son de las webs que sirven una pantalla
#: anti-robots en vez de la página: al volver a pedirla suele llegar la buena,
#: porque la decisión depende del momento y no de la petición en sí.
ERRORES_TRANSITORIOS = (
    "403", "forbidden", "429", "too many requests", "timed out",
    "unexpected response", "challenge",
)
INTENTOS_TRANSITORIOS = 3

#: Nivel al que se iguala el volumen, en el estándar EBU R128.
#:
#: -14 LUFS es lo que usan las plataformas de streaming, así que lo descargado
#: suena al mismo nivel que el resto de lo que escucha el teléfono.
NIVEL_SONORIDAD = "I=-14:TP=-1.5:LRA=11"

#: Coletillas de videoclip que sobran en el nombre de una canción.
#:
#: Se buscan solo dentro de paréntesis o corchetes: «Live» suelto puede ser
#: parte del título de verdad, pero «(Live)» al final nunca lo es.
#: El «(?i)» va dentro del patrón porque yt-dlp lo compila sin banderas.
RUIDO_TITULO = (
    r"(?i)\s*[\(\[][^)\]]*\b(?:official|oficial|video|videoclip|lyrics?|letra|"
    r"audio|hd|hq|4k|8k|mv|remaster(?:ed)?|visualizer|visualiser|"
    r"en\s+vivo|live)\b[^)\]]*[\)\]]"
)

#: Recorte al cuadrado centrado, del lado del menor de los dos.
#:
#: La miniatura de YouTube es 16:9, y de carátula de disco queda fatal en
#: cualquier reproductor: sale el fotograma estirado o con franjas.
RECORTE_CUADRADO = "crop='min(iw,ih)':'min(iw,ih)'"

#: Lado de la carátula que se incrusta, en píxeles.
#:
#: Más que el ancho de cualquier móvil (la portada del reproductor va de borde
#: a borde) y el mínimo que piden Bandcamp y Apple Podcasts al subirla. Apple
#: y Deezer la sirven ya a esta medida, sin que haya que recomprimirla.
LADO_PORTADA = 1400

#: Calidad JPEG de FFmpeg («-q:v»): 2 equivale a una calidad de 90 a 95.
#:
#: El mjpeg de FFmpeg siempre sale en línea base, no progresivo, que es lo que
#: leen también los reproductores de coche.
CALIDAD_JPEG_PORTADA = "2"

#: Por encima de este peso se recomprime aunque ya sea un JPEG cuadrado.
PESO_MAX_PORTADA = 1024 * 1024

#: Lo más que se baja de una portada. Más es un original enorme o no es una imagen.
TOPE_DESCARGA_PORTADA = 20 * 1024 * 1024

#: Con 2000 o más, la CDN de Deezer responde 403; hasta 1900 sirve la nativa.
LADO_MAX_DEEZER = 1900

#: El mayor «imagesize» que admite la API de Jamendo.
LADO_MAX_JAMENDO = 600

#: El md5 de un archivo vacío: es el hueco de Deezer cuando no hay carátula.
DEEZER_SIN_PORTADA = "d41d8cd98f00b204e9800998ecf8427e"

#: Recorte al cuadrado y escalado que nunca agranda.
#:
#: Sobre un cuadrado es idempotente: aplicarlo dos veces no cambia nada.
FILTRO_PORTADA = (
    RECORTE_CUADRADO
    + f",scale='min(iw,{LADO_PORTADA})':'min(ih,{LADO_PORTADA})':flags=lanczos"
)

#: El JPEG en 4:2:0: desde un PNG, FFmpeg elegiría 4:4:4 y pesaría el doble.
SUBMUESTREO_PORTADA = "yuvj420p"

#: Cómo se reparte «Artista - Tema» dentro del título.
PLANTILLA_ETIQUETAS = "%(artist)s - %(track)s"

#: Nombre de cada pista al partir un álbum por capítulos.
#:
#: «Artista - Tema», como cualquier otra descarga, para que la biblioteca la
#: agrupe por artista; el número va junto al identificador para que dos
#: capítulos con el mismo nombre no se pisen.
PLANTILLA_CAPITULO = "%(artist,uploader|Varios)s - %(section_title)s [%(id)s-%(section_number)02d].%(ext)s"

#: La API pública de Audius. No pide clave: basta con decir quién pregunta.
AUDIUS_API = "https://api.audius.co/v1"
APP_AUDIUS = "tumbao"

#: Las direcciones de una pista de Audius: «audius.co/artista/tema».
ES_AUDIUS = re.compile(r"https?://(?:www\.)?audius\.co/[^/?#]+/[^/?#]+")

#: El buscador público de la web de Bandcamp.
BUSCADOR_BANDCAMP = "https://bandcamp.com/api/bcsearch_public_api/1/autocomplete_elastic"

#: Tamaño de cada trozo al bajar un archivo grande en varias conexiones.
TROZO_PARALELO = 4 * 1024 * 1024

#: Cuántas conexiones a la vez para un archivo en trozos. Medido: con cuatro,
#: el WAV original de Audius bajó un 58 % más rápido que con una.
CONEXIONES_PARALELAS = 4

#: Formatos que no pierden nada. Si el destino es uno de estos, se busca el
#: mejor origen, sin pérdida incluido; si no, sobra bajar un original enorme.
FORMATOS_SIN_PERDIDA = ("flac", "wav", "alac")

#: Prefijo de búsqueda del motor, por fuente. Las demás van por su propia API.
PREFIJOS_BUSQUEDA = {"youtube": "ytsearch", "soundcloud": "scsearch"}

#: Colecciones del Internet Archive donde se busca, todas de libre descarga.
#:
#: «etree» son conciertos que los grupos dejan compartir; «netlabels», sellos
#: que publican gratis (mucha electrónica); «georgeblood», el Great 78
#: Project, discos de pizarra de 1900 a 1960 digitalizados. Solo se piden
#: fichas sin pérdida: lo demás que se puede buscar ya llega comprimido.
COLECCIONES_ARCHIVE = ("etree", "netlabels", "georgeblood")

#: Fuera de esas colecciones, lo que declara una licencia libre en «licenseurl».
#:
#: Así entran Musopen, las Open Goldberg y los netlabels que no cuelgan de
#: «netlabels», y se quedan fuera las colecciones de derechos dudosos, que no
#: declaran ninguna. Van con comodines y sin «/», porque con una barra dentro
#: del comodín su buscador da error (medido por orbitape).
LICENCIAS_ARCHIVE = ("creativecommons", "publicdomain")

#: Los formatos sin pérdida que se buscan, como los nombra el Archive.
#:
#: «24bit Flac» se pide con «24bit*» y no entre comillas: el comodín cubre ese
#: nombre lo trate el buscador como palabras sueltas o como una sola.
FORMATOS_ARCHIVE = ("FLAC", "24bit*", "WAVE")


def calidad_archive(formatos: object) -> AudioQuality | None:
    """La calidad de una ficha del Archive según los formatos que dice tener.

    Es la única fuente que dice los bits antes de bajar nada: al FLAC de 24
    bits lo llama «24bit Flac», con ese nombre oficial. El motor baja el
    original, que es ese cuando lo hay.
    """
    lista = formatos if isinstance(formatos, list) else [formatos]
    nombres = {str(f).strip().lower() for f in lista if f}
    if "24bit flac" in nombres:
        return AudioQuality("flac", bits=24)
    if "flac" in nombres:
        return AudioQuality("flac")
    if "wave" in nombres:
        return AudioQuality("wav")
    return None

#: La API pública de Jamendo: música con licencia Creative Commons.
JAMENDO_API = "https://api.jamendo.com/v3.0"

#: De dónde sale la clave de Jamendo, que es de la app y no del usuario.
#:
#: La variable de entorno manda; si no está, el archivo junto al núcleo. El
#: archivo es lo que lleva el APK: GitHub Actions lo escribe desde un secreto
#: antes de compilar, y git lo ignora para que la clave no acabe publicada.
VARIABLE_JAMENDO = "JAMENDO_CLIENT_ID"

#: El buscador público de hearthis.at. Sin clave.
BUSCADOR_HEARTHIS = "https://api-v2.hearthis.at/search/"

#: El directorio de podcasts de Apple. Sin clave: da el RSS de cada programa.
BUSCADOR_PODCASTS = "https://itunes.apple.com/search"

#: Marca con la que un episodio recuerda de qué programa (RSS) salió.
#:
#: Bajado suelto, un episodio pierde su título: el motor solo ve un MP3 y lo
#: llama por el nombre del archivo («micro1elizabeth...-ivoox16758032»). Bajado
#: desde su programa, el título del RSS viaja con él.
MARCA_EPISODIO = "#tumbao-episodio="


def enlace_de_archive(identificador: str) -> str:
    """La página de una pista suelta del Archive: «details/<álbum>/<archivo>».

    El motor lee el nombre con unquote_plus, así que un «+» del nombre tiene
    que ir como %2B o volvería convertido en espacio.
    """
    return "https://archive.org/details/" + quote(identificador, safe="/")


def enlace_de_episodio(programa: str, episodio: str) -> str:
    """La dirección con la que se baja un episodio sin perder su título."""
    return f"{programa}{MARCA_EPISODIO}{quote(episodio, safe='')}"


def partir_episodio(url: str) -> tuple[str, str] | None:
    """El programa y el episodio de una dirección de [enlace_de_episodio]."""
    if MARCA_EPISODIO not in url:
        return None
    programa, _, episodio = url.partition(MARCA_EPISODIO)
    return programa, unquote(episodio)

#: Las direcciones de una pista de Jamendo: «jamendo.com/track/123».
ES_JAMENDO = re.compile(r"https?://(?:www\.)?jamendo\.com/track/(\d+)")

#: La descarga oficial de una pista, por formato.
#:
#: Medido: sirve el FLAC de verdad (empieza por «fLaC», unos 13 MB por
#: tema), el MP3 VBR y el OGG. El extractor de yt-dlp pide el FLAC a otra
#: dirección, la del reproductor web, que responde 404.
DESCARGA_JAMENDO = "https://prod-1.storage.jamendo.com/download/track/{ident}/{formato}/"
ARCHIVO_JAMENDO = Path(__file__).with_name("clave_jamendo.txt")


def clave_jamendo() -> str | None:
    """La clave de Jamendo, o None si nadie la ha puesto."""
    clave = os.environ.get(VARIABLE_JAMENDO, "").strip()
    if not clave and ARCHIVO_JAMENDO.is_file():
        clave = ARCHIVO_JAMENDO.read_text(encoding="utf-8").strip()
    return clave or None


def formatos_jamendo(ident: str) -> list[dict]:
    """Lo que se puede bajar de una pista de Jamendo, de peor a mejor."""
    formatos: tuple[dict, ...] = (
        {"format_id": "ogg", "ext": "ogg", "acodec": "vorbis", "abr": 112},
        {"format_id": "mp32", "ext": "mp3", "acodec": "mp3", "abr": 192},
        {"format_id": "flac", "ext": "flac", "acodec": "flac"},
    )
    return [
        {**f, "url": DESCARGA_JAMENDO.format(ident=ident, formato=f["format_id"]),
         "vcodec": "none", "quality": calidad}
        for calidad, f in enumerate(formatos)
    ]


def calidad_jamendo(pista: dict) -> AudioQuality | None:
    """FLAC si el artista deja bajar la pista; si no, None.

    Jamendo solo sirve el FLAC de lo que el artista deja descargar
    (`audiodownload_allowed`); con lo demás su API responde 404. Ofrecer una
    pista que luego no se puede bajar sería prometer en falso.
    """
    return AudioQuality("flac") if pista.get("audiodownload_allowed") else None


def acciones_etiquetas() -> tuple:
    """Acciones de MetadataParser para dejar el título en artista y tema.

    Primero se quitan las coletillas y después se parte: al revés, el ruido se
    quedaría pegado al nombre del tema. Las constantes se importan aquí y no
    arriba por lo mismo que el motor: sin yt-dlp, el error debe ser el nuestro.
    """
    try:
        from yt_dlp.postprocessor.metadataparser import MetadataParserPP
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc
    acciones = MetadataParserPP.Actions
    return (
        (acciones.REPLACE, "title", RUIDO_TITULO, ""),
        (acciones.INTERPRET, "title", PLANTILLA_ETIQUETAS),
    )


def _es_transitorio(error: Exception) -> bool:
    mensaje = str(error).lower()
    return any(pista in mensaje for pista in ERRORES_TRANSITORIOS)


def _cargar_motor():
    """Importa yt-dlp tarde para poder explicar la falta de dependencias.

    No toca FFmpeg: consultar un video no lo necesita, y en Android el paquete
    imageio-ffmpeg no sirve porque sus binarios son de escritorio.
    """
    try:
        from yt_dlp import YoutubeDL
        from yt_dlp.utils import YoutubeDLError, download_range_func
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc
    return YoutubeDL, YoutubeDLError, download_range_func


def _cargar_ffmpeg():
    """Devuelve el localizador de FFmpeg de imageio-ffmpeg, solo al descargar."""
    try:
        from imageio_ffmpeg import get_ffmpeg_exe
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc
    return get_ffmpeg_exe


def _runtimes_js() -> dict:
    return {nombre: {} for nombre in ("deno", "node") if shutil.which(nombre)}


def configurar_entorno(binarios: str, librerias: str = "") -> None:
    """Registra binarios propios (FFmpeg, ffprobe) para esta plataforma.

    En Android no existe imageio-ffmpeg: los ejecutables llegan dentro del APK.
    Basta con ponerlos en el PATH para que el resto del adaptador los encuentre
    como si fueran los del sistema, sin ninguna rama especial por plataforma.
    """
    rutas = os.environ.get("PATH", "").split(os.pathsep)
    if binarios and binarios not in rutas:
        os.environ["PATH"] = binarios + os.pathsep + os.environ.get("PATH", "")
    if librerias:
        # El ejecutable de FFmpeg carga libavcodec y compania desde aqui.
        os.environ["LD_LIBRARY_PATH"] = librerias


def _preparar_ffmpeg() -> str:
    """Devuelve la ruta de FFmpeg y se asegura de que también esté en el PATH.

    Para el recorte de fragmentos, yt-dlp comprueba la disponibilidad de FFmpeg
    buscándolo en el PATH e ignora ffmpeg_location (así lo documenta su propio
    código). El binario de imageio-ffmpeg no se llama ffmpeg, de modo que se
    crea un alias junto al original la primera vez.
    """
    encontrado = shutil.which("ffmpeg")
    if encontrado:
        return encontrado
    try:
        localizador = _cargar_ffmpeg()
    except DownloadError:
        # Sin imageio-ffmpeg y sin FFmpeg en el PATH: pasa en Android si los
        # binarios del APK no llegaron a registrarse. Hablar de pip no ayuda.
        raise DownloadError(
            "No se encontró FFmpeg, necesario para unir video y audio o crear MP3.") from None
    original = Path(localizador())
    alias = original.with_name("ffmpeg.exe" if os.name == "nt" else "ffmpeg")
    if not alias.exists():
        try:
            os.link(original, alias)
        except OSError:
            try:
                shutil.copy2(original, alias)
            except OSError:
                return str(original)
    carpeta = str(alias.parent)
    if carpeta not in os.environ.get("PATH", "").split(os.pathsep):
        os.environ["PATH"] = carpeta + os.pathsep + os.environ.get("PATH", "")
    return str(alias)


#: Fallos conocidos del motor y qué contarle a quien está delante.
#:
#: Lo que escupe yt-dlp está en inglés y habla de cosas que no le dicen nada a
#: quien solo quería una canción. Aquí se traduce y, cuando hay salida, se
#: sugiere: un mensaje que no dice qué hacer es medio mensaje.
EXPLICACIONES: tuple[tuple[str, str], ...] = (
    ("drm protected",
     "Esa pista está protegida por su sello y no se puede descargar. "
     "Prueba a buscar la misma canción en YouTube."),
    ("requiring login",
     "Ese contenido pide iniciar sesión, y esta aplicación no usa cuentas."),
    ("sign in to confirm",
     "La web pide iniciar sesión para comprobar que no eres un robot. "
     "Inténtalo más tarde o busca la canción en otra fuente."),
    ("private video", "Ese vídeo es privado."),
    ("video unavailable", "Ese vídeo ya no está disponible."),
    ("members-only", "Ese contenido es solo para miembros del canal."),
    ("requested format is not available",
     "No hay ningún formato descargable para ese enlace."),
    ("no space left", "No queda espacio libre en el teléfono."),
    ("unexpected response",
     "La web respondió con una pantalla de verificación en vez de la página. "
     "Suele arreglarse probando de nuevo en un rato."),
)


def codec_legible(acodec: str | None, ext: str | None = None) -> str:
    """El códec como lo diría una persona: «aac» y no «mp4a.40.2».

    Si el motor no lo sabe, se deduce de la extensión: el archivo original que
    algunos artistas dejan bajar en SoundCloud llega así, sin códec declarado.
    """
    codec = (acodec or "").lower()
    if not codec or codec == "none":
        codec = (ext or "").lower()
    if codec.startswith("mp4a") or codec == "m4a":
        return "aac"
    if codec.startswith("pcm"):
        return "pcm"
    if codec in ("aif", "aiff"):
        return "aiff"
    return codec or "desconocido"


def calidad_de(info: dict) -> AudioQuality:
    """La calidad del audio que eligió el motor, venga suelto o junto al vídeo."""
    elegidos = info.get("requested_formats") or [info]
    audio = next(
        (f for f in elegidos if (f.get("acodec") or "none") != "none"
         or f.get("ext") in ("flac", "wav", "mp3", "m4a", "opus", "ogg")),
        None,
    )
    if audio is None:
        raise DownloadError("Ese enlace no tiene audio.")
    kbps = audio.get("abr") or audio.get("tbr")
    hz = audio.get("asr")
    return AudioQuality(
        codec=codec_legible(audio.get("acodec"), audio.get("ext")),
        kbps=round(float(kbps), 1) if kbps else None,
        hz=int(hz) if hz else None,
    )


def original_sin_perdida(pista: dict) -> str | None:
    """La extensión del original de una pista de Audius, si se deja bajar y no pierde.

    El artista decide si su pista se puede descargar, y Audius entonces sirve
    el archivo que subió. Si es un MP3 no aporta nada frente al streaming;
    si es un WAV o un FLAC, es el sonido entero.
    """
    if not (pista.get("is_downloadable") and pista.get("is_original_available")):
        return None
    if pista.get("is_download_gated"):
        return None
    extension = Path(pista.get("orig_filename") or "").suffix.lower().lstrip(".")
    extension = "aiff" if extension == "aif" else extension
    return extension if extension in ("wav", "flac", "aiff") else None


def calidad_audius(pista: dict) -> AudioQuality | None:
    """Lo que da una pista de Audius, o None si no se puede escuchar sin pagar.

    Medido: su streaming es MP3 a 320 kb/s, cabecera a cabecera.
    """
    if pista.get("is_stream_gated") or pista.get("is_streamable") is False:
        return None
    original = original_sin_perdida(pista)
    return AudioQuality(original) if original else AudioQuality("mp3", 320.0)


@functools.cache
def _extractor_audius():
    """Un extractor de Audius que sabe bajar el original, no solo escucharlo.

    El que trae el motor solo pide el streaming. Este ofrece también el
    archivo que subió el artista cuando lo deja bajar, y la selección de
    formato de siempre se queda con el mejor: si es un WAV, el WAV.
    """
    try:
        from yt_dlp.extractor.common import InfoExtractor
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc

    class AudiusOriginalIE(InfoExtractor):
        IE_NAME = "audius:original"
        _VALID_URL = ES_AUDIUS.pattern

        def _real_extract(self, url):
            pista = self._download_json(
                f"{AUDIUS_API}/resolve", url,
                query={"url": url, "app_name": APP_AUDIUS},
                note="Consultando la pista en Audius")["data"]
            if calidad_audius(pista) is None:
                self.raise_no_formats(
                    "Esa pista de Audius es de pago o está restringida.", expected=True)
            ident = pista["id"]
            formatos = [{
                "format_id": "mp3-320",
                "url": f"{AUDIUS_API}/tracks/{ident}/stream?app_name={APP_AUDIUS}",
                "ext": "mp3",
                "acodec": "mp3",
                "abr": 320,
                "vcodec": "none",
            }]
            original = original_sin_perdida(pista)
            if original:
                formatos.append(self._formato_original(ident, original))
            autor = (pista.get("user") or {}).get("name")
            return {
                "id": ident,
                "title": pista.get("title") or ident,
                "uploader": autor,
                "artist": autor,
                "duration": pista.get("duration"),
                "thumbnail": (pista.get("artwork") or {}).get("1000x1000"),
                "webpage_url": url,
                "formats": formatos,
            }

        def _formato_original(self, ident: str, extension: str) -> dict:
            """El original, en trozos si se sabe cuánto pesa.

            Pesa mucho (un WAV de cuatro minutos, 70 MB), y bajarlo por una
            sola conexión era lo que hacía eterna la descarga en el teléfono.
            En trozos, el motor los pide a la vez y luego los junta.
            """
            direccion = f"{AUDIUS_API}/tracks/{ident}/download?app_name={APP_AUDIUS}"
            formato: dict = {
                "format_id": "original",
                "url": direccion,
                "ext": extension,
                "acodec": extension,
                "vcodec": "none",
            }
            try:
                from yt_dlp.networking import HEADRequest

                respuesta = self._request_webpage(
                    HEADRequest(direccion), ident, note="Midiendo el original", fatal=False)
                total = int((respuesta.headers.get("Content-Length") if respuesta else 0) or 0)
                final = respuesta.url if respuesta else ""
            except (ValueError, ImportError):
                total, final = 0, ""
            if total > TROZO_PARALELO and final:
                formato |= {
                    "url": final,
                    "filesize": total,
                    "protocol": "http_dash_segments",
                    "fragments": [{"url": final, "byte_range": r} for r in trozos(total)],
                }
            return formato

    return AudiusOriginalIE


def necesita_portada_oficial(url: str) -> bool:
    """Si la imagen que trae el enlace es un fotograma y no la portada.

    Solo pasa con YouTube. En Audius, Bandcamp, SoundCloud o el Archive la
    imagen ya es la del disco que subió el artista: buscar otra fuera cuesta
    tiempo y, peor, puede cambiarla por la de otra versión (a un remix, la
    del tema original).
    """
    try:
        anfitrion = (urlparse(url).hostname or "").lower()
    except ValueError:
        return False
    return anfitrion == "youtu.be" or anfitrion.endswith("youtube.com")


def trozos(total: int, tamano: int = TROZO_PARALELO) -> list[dict]:
    """Los rangos de bytes para bajar un archivo en varias conexiones.

    El final de cada rango es exclusivo, como lo espera el motor.
    """
    return [{"start": inicio, "end": min(inicio + tamano, total)}
            for inicio in range(0, total, tamano)]


def _extraer_episodio(engine, programa: str, episodio: str, **opciones):
    """Un episodio sacado de su programa, con el título y la fecha del RSS."""
    lista = engine.extract_info(programa, download=False, process=False) or {}
    entrada = next((e for e in lista.get("entries") or [] if e and e.get("url") == episodio), None)
    if entrada is None:
        raise DownloadError("Ese episodio ya no está en el programa.")
    # El motor le pone de identificador la dirección entera, y el archivo se
    # llamaba «Tema [https www.ivoox.com 16758032].mp3», con la dirección
    # escrita con dos puntos y barras de otro alfabeto. Uno corto, fijo
    # para cada episodio, sirve igual para no bajarlo dos veces.
    entrada = {**entrada, "id": "ep-" + hashlib.sha1(episodio.encode()).hexdigest()[:10]}
    if not opciones.get("process", True):
        return entrada
    return engine.process_ie_result(entrada, download=opciones.get("download", True))


@functools.cache
def _extractor_jamendo():
    """El extractor de Jamendo del motor, pero bajando de la descarga oficial.

    Los datos de la pista (título, artista, carátula) se siguen sacando con
    el del motor; solo cambian las direcciones de los formatos.
    """
    try:
        from yt_dlp.extractor.jamendo import JamendoIE
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc

    class JamendoDescargaIE(JamendoIE):
        IE_NAME = "jamendo:descarga"

        def _real_extract(self, url):
            info = super()._real_extract(url)
            info["formats"] = formatos_jamendo(str(info["id"]))
            return info

    return JamendoDescargaIE


#: La API de Wikimedia Commons, el archivo de medios libres de la Wikipedia.
API_COMMONS = "https://commons.wikimedia.org/w/api.php"

#: Cómo se presenta la app ante Wikimedia.
#:
#: Su política con los robots pide un nombre y un enlace de contacto, y a
#: quien finge ser un navegador le responde 403: el «Mozilla/5.0» que se manda
#: a las demás fuentes aquí no vale.
AGENTE_COMMONS = "Tumbao/1.0 (https://github.com/Ruben716/descargar-mp3-o-mp4; proyecto academico)"

#: Las direcciones de un archivo de Commons: «commons.wikimedia.org/wiki/File:...».
ES_COMMONS = re.compile(r"https?://commons\.wikimedia\.org/wiki/File:[^/#?]+")

#: Lo que delata una pronunciación y no una grabación musical.
#:
#: Casi todo el audio de Commons son palabras sueltas (Lingua Libre sube
#: millones, con nombres como «LL-Q1321 (spa)-...»): sin este filtro, buscar
#: «agua» daría cien maneras de decirlo.
ES_PRONUNCIACION = re.compile(r"pronunciation|pronounc|lingua[ _]libre|\bLL-Q\d", re.IGNORECASE)

#: Las licencias que dejan bajar y compartir: dominio público, CC0, CC BY y
#: CC BY-SA, con su versión detrás. Commons admite otras (la GFDL, el uso
#: legítimo) que no se ofrecen, igual que una que no se sepa cuál es.
LICENCIA_LIBRE = re.compile(
    r"^(?:cc0\b.*|public domain\b.*|pd\b.*|cc[ -]by(?:[ -]sa)?(?:[ -]\d.*)?)$", re.IGNORECASE)

#: Lo que dura menos que esto es un efecto o una muestra, no una pieza.
DURACION_MINIMA_COMMONS = 30

#: El códec de un archivo de Commons según su extensión.
#:
#: Un Ogg puede llevar Vorbis, Opus o hasta FLAC dentro, y la extensión no lo
#: dice: se llama «ogg», que es lo que se sabe, en vez de adivinar.
CODEC_COMMONS = {
    "flac": "flac", "wav": "wav", "mp3": "mp3", "opus": "opus",
    "ogg": "ogg", "oga": "ogg", "webm": "webm", "m4a": "aac",
}


def texto_plano(valor: object) -> str:
    """El texto de un campo de Commons, que llega en HTML: «<a href=...>Musopen</a>»."""
    sin_etiquetas = re.sub(r"<[^>]+>", " ", str(valor or ""))
    return re.sub(r"\s+", " ", html.unescape(sin_etiquetas)).strip()


def kbps_medios(tamano: object, segundos: object) -> float | None:
    """Los kb/s de media de un archivo entero: lo que pesa entre lo que dura."""
    try:
        peso, duracion = float(str(tamano)), float(str(segundos))
    except ValueError:
        return None
    if peso <= 0 or duracion <= 0:
        return None
    return float(round(peso * 8 / duracion / 1000))


def calidad_commons(nombre: str, tamano: object = None, segundos: object = None) -> AudioQuality:
    """Lo que da un archivo de Commons, que siempre es el que se subió.

    Sin pérdida si es un FLAC o un WAV (los bits no se saben hasta bajarlo);
    si no, el códec y los kb/s de media, que salen del tamaño y la duración
    sin pedir nada más.
    """
    extension = Path(nombre).suffix.lower().lstrip(".")
    codec = CODEC_COMMONS.get(extension, extension or "desconocido")
    if codec in CODECS_SIN_PERDIDA:
        return AudioQuality(codec)
    return AudioQuality(codec, kbps_medios(tamano, segundos))


def pagina_commons(nombre: str) -> str:
    """La dirección de la ficha de un archivo de Commons, por su nombre."""
    return "https://commons.wikimedia.org/wiki/File:" + quote(nombre.replace(" ", "_"), safe="()_,.-!'")


def resultado_commons(pagina: dict) -> VideoInfo | None:
    """Un resultado de la búsqueda en Commons, o None si no se ofrece.

    Fuera lo que no es audio grabado (un MIDI son notas, no sonido), lo que
    dura menos de medio minuto, las pronunciaciones y lo que no tiene una
    licencia libre declarada.
    """
    titulo = str(pagina.get("title") or "")
    info = (pagina.get("imageinfo") or [{}])[0]
    meta = info.get("extmetadata") or {}

    def campo(nombre: str) -> str:
        return texto_plano((meta.get(nombre) or {}).get("value"))

    mime = str(info.get("mime") or "")
    if not titulo or not info.get("url") or "midi" in mime:
        return None
    if not (mime.startswith("audio/") or mime == "application/ogg"):
        return None
    duracion = info.get("duration")
    if not isinstance(duracion, (int, float)):
        duracion = None
    if duracion is not None and duracion < DURACION_MINIMA_COMMONS:
        return None
    if ES_PRONUNCIACION.search(titulo) or ES_PRONUNCIACION.search(campo("Categories")):
        return None
    if not LICENCIA_LIBRE.match(campo("LicenseShortName")):
        return None
    nombre = titulo.partition(":")[2] or titulo
    direccion = str(info.get("descriptionurl") or "")
    autor = campo("Artist")
    return VideoInfo(
        title=campo("ObjectName") or Path(nombre).stem,
        # A veces es una ficha entera de intérpretes y compositor.
        uploader=(autor[:77] + "...") if len(autor) > 80 else (autor or None),
        duration=float(duracion) if duracion is not None else None,
        url=direccion if ES_COMMONS.match(direccion) else pagina_commons(nombre),
        quality=calidad_commons(nombre, info.get("size"), duracion),
    )


def formatos_commons(formatos: list[dict], segundos: object = None) -> list[dict]:
    """El original de un audio de Commons, listo para que el motor lo elija.

    El extractor del motor no le pone «vcodec» al original, solo a las copias
    Ogg que hace Commons, y con «ba» el motor se quedaba con una copia con
    pérdida en vez del FLAC. Esas copias, además, son recompresiones del mismo
    archivo y siempre peores que él: se quitan, y así ni pidiendo MP3 se
    recomprime una recompresión. Un vídeo se deja como viene.
    """
    if any((f.get("height") or 0) > 0 or f.get("vcodec") not in (None, "none") for f in formatos):
        return formatos
    original = next((f for f in formatos if f.get("format_id") == "source" and f.get("url")), None)
    if original is None:
        return formatos
    extension = Path(urlparse(str(original["url"])).path).suffix.lower().lstrip(".")
    # Un MIDI no es audio grabado: el motor no lo sabría sonar, y la copia
    # que sintetiza Commons es lo único que se oye. Se deja como viene.
    if not extension or extension not in CODEC_COMMONS:
        return formatos
    return [{
        **original,
        "ext": extension,
        "acodec": calidad_commons(f"original.{extension}").codec,
        "vcodec": "none",
        "abr": kbps_medios(original.get("filesize"), segundos),
    }]


@functools.cache
def _extractor_commons():
    """El extractor de Commons del motor, pero quedándose con el original.

    Los datos (título, autor, licencia) los sigue sacando el del motor, que
    ya se presenta con un User-Agent propio; solo cambian los formatos.
    """
    try:
        from yt_dlp.extractor.wikimedia import WikimediaIE
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc

    class CommonsOriginalIE(WikimediaIE):
        IE_NAME = "wikimedia:original"

        def _real_extract(self, url):
            info = super()._real_extract(url)
            info["formats"] = formatos_commons(info.get("formats") or [], info.get("duration"))
            return info

    return CommonsOriginalIE


#: La API pública de ccMixter (motor ccHost): remixes, a cappellas e
#: instrumentales con licencia Creative Commons. Sin clave.
API_CCMIXTER = "https://ccmixter.org/api/query"

#: Sin esta cabecera su servidor corta el «hotlink»: 403 al pedir el MP3 con
#: otra procedencia, 206 con esta. Va también en la búsqueda, por lo mismo.
CABECERAS_CCMIXTER = {"Referer": "https://ccmixter.org/"}

#: Cuántas subidas se piden de una vez, como mucho.
#:
#: Su API repite el cuerpo entero en la cabecera «X-JSON», y Python no admite
#: una cabecera de más de 64 KB: lanza LineTooLong. Con 25 subidas medía de
#: 100 a 160 KB; con 10 cabe. Y por encima de 25 responde 200 sin nada.
LIMITE_CCMIXTER = 10

#: Las direcciones de una subida: «ccmixter.org/files/usuario/12345».
ES_CCMIXTER = re.compile(r"https?://(?:www\.)?ccmixter\.org/files/[^/?#]+/(?P<id>\d+)")

#: Un número con ceros delante, que su JSON trae (el «bpm») y no es JSON válido.
CEROS_CCMIXTER = re.compile(r'(":\s*)0+(\d)')

#: Comillas que no están dentro de una palabra. Una búsqueda que acaba en «'»
#: la rechaza su servidor con un «Illegal»; la de «don't» se queda como está.
#: El apóstrofo tipográfico va por su código (\u2019), que a simple vista no
#: se distingue de otros signos parecidos.
COMILLAS_SUELTAS = re.compile(r"(?<!\w)['\"\u2019]|['\"\u2019](?!\w)")

#: Los kb/s que puede tener un MP3 a velocidad constante.
BITRATES_MP3 = (32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320)

#: Los extras de una subida que no son la canción: las muestras, las pistas
#: sueltas o la voz sola.
EXTRAS_CCMIXTER = ("samples", "stems", "pella")


def json_ccmixter(texto: str):
    """El JSON de ccMixter, arreglado: trae ceros a la izquierda y caracteres de control."""
    return json.loads(CEROS_CCMIXTER.sub(r"\1\2", texto), strict=False)


def segundos_ccmixter(duracion: object) -> float | None:
    """«3:16» en segundos. ccMixter da la duración así y no en número."""
    try:
        return parse_timestamp(str(duracion)) if duracion else None
    except DownloadError:
        return None


def archivo_ccmixter(subida: dict) -> dict | None:
    """El archivo de la canción dentro de una subida de ccMixter.

    Una subida trae varios: la mezcla y, a veces, extras (las muestras en un
    ZIP, la voz sola). La mezcla es el primero de audio que no es un extra;
    los FLAC que trae alguna suelen ser muestras, no la canción, así que no se
    ofrecen aunque «suenen mejor». Si todo son extras (una a cappella que se
    sube como tal), la canción es el primero de audio.
    """
    audios = [
        a for a in subida.get("files") or []
        if isinstance(a, dict) and a.get("download_url")
        and (a.get("file_format_info") or {}).get("media-type") == "audio"
    ]

    def extra(archivo: dict) -> bool:
        datos = archivo.get("file_extra")
        return isinstance(datos, dict) and datos.get("type") in EXTRAS_CCMIXTER

    return next((a for a in audios if not extra(a)), audios[0] if audios else None)


def calidad_ccmixter(archivo: dict) -> AudioQuality:
    """Lo que da el archivo de una subida, sacado de lo que dice su API.

    Los kb/s no los da: se calculan con el peso y la duración. En un MP3 a
    velocidad constante se redondean al valor estándar más cercano, porque lo
    que sobra es la cabecera y la carátula, no sonido.
    """
    formato = archivo.get("file_format_info") or {}
    extension = str(formato.get("default-ext")
                    or Path(urlparse(str(archivo.get("download_url"))).path).suffix.lstrip("."))
    codec = codec_legible(None, extension.lower())
    frecuencia = str(formato.get("sr") or "").lower().rstrip("k")
    # «44k» son 44 100 Hz y «48k», 48 000: el redondeo de ccHost.
    hz = {"11": 11025, "22": 22050, "44": 44100, "88": 88200}.get(
        frecuencia, int(frecuencia) * 1000 if frecuencia.isdigit() else None)
    if codec in CODECS_SIN_PERDIDA:
        return AudioQuality(codec, hz=hz)
    kbps = kbps_medios(archivo.get("file_rawsize"), segundos_ccmixter(formato.get("ps")))
    if kbps and codec == "mp3" and str(formato.get("br") or "").upper() == "CBR":
        medido = kbps
        estandar = min(BITRATES_MP3, key=lambda b: abs(b - medido))
        if abs(estandar - medido) <= estandar * 0.05:
            kbps = float(estandar)
    return AudioQuality(codec, kbps, hz)


def pagina_ccmixter(subida: dict) -> str | None:
    """La dirección de la ficha de una subida, la que entiende su extractor."""
    pagina = str(subida.get("file_page_url") or "")
    if ES_CCMIXTER.match(pagina):
        return pagina
    usuario, ident = subida.get("user_name"), subida.get("upload_id")
    if usuario and str(ident or "").isdigit():
        return f"https://ccmixter.org/files/{quote(str(usuario))}/{ident}"
    return None


def info_ccmixter(subida: dict) -> dict | None:
    """Lo que el motor necesita para bajar una subida de ccMixter."""
    archivo = archivo_ccmixter(subida)
    if archivo is None or subida.get("upload_id") is None:
        return None
    calidad = calidad_ccmixter(archivo)
    formato = archivo.get("file_format_info") or {}
    extension = str(formato.get("default-ext") or calidad.codec)
    autor = subida.get("user_real_name") or subida.get("user_name")
    return {
        "id": str(subida["upload_id"]),
        "title": str(subida.get("upload_name") or subida["upload_id"]),
        "uploader": autor,
        "artist": autor,
        "duration": segundos_ccmixter(formato.get("ps")),
        "license": subida.get("license_name"),
        "webpage_url": pagina_ccmixter(subida),
        "formats": [{
            "format_id": extension,
            "url": str(archivo["download_url"]),
            "ext": extension,
            "acodec": calidad.codec,
            "vcodec": "none",
            "abr": calidad.kbps,
            "asr": calidad.hz,
            "filesize": archivo.get("file_rawsize"),
            "http_headers": dict(CABECERAS_CCMIXTER),
        }],
    }


@functools.cache
def _extractor_ccmixter():
    """Un extractor para ccMixter, que el motor no trae.

    Sin él, el genérico bajaría la página web y no el audio; o, con la
    dirección directa del MP3, sin título ni artista.
    """
    try:
        from yt_dlp.extractor.common import InfoExtractor
        from yt_dlp.utils import ExtractorError
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc

    class CcMixterIE(InfoExtractor):
        IE_NAME = "ccmixter"
        _VALID_URL = ES_CCMIXTER.pattern

        def _real_extract(self, url):
            ident = self._match_id(url)
            texto = self._download_webpage(
                API_CCMIXTER, ident, query={"f": "json", "ids": ident},
                headers=CABECERAS_CCMIXTER, note="Consultando la subida en ccMixter")
            try:
                subidas = json_ccmixter(texto)
            except ValueError as exc:
                raise ExtractorError(f"ccMixter respondió algo que no se entiende: {exc}",
                                     expected=True) from exc
            subida = next((s for s in subidas if isinstance(s, dict)), None) \
                if isinstance(subidas, list) else None
            if subida is None:
                raise ExtractorError("Esa subida ya no está en ccMixter.", expected=True)
            info = info_ccmixter(subida)
            if info is None:
                raise ExtractorError("Esa subida de ccMixter no trae audio.", expected=True)
            return {**info, "webpage_url": url}

    return CcMixterIE


#: El buscador de YouTube Music. «#songs» es su sección de canciones, que el
#: motor traduce al filtro que usa la web; sin cuenta.
BUSCADOR_YTMUSIC = "https://music.youtube.com/search"

#: Lo que separa artistas, álbum y duración en una fila de YouTube Music. Va
#: por su código porque a simple vista se confunde con otros puntos.
PUNTO_YTMUSIC = chr(0x2022)

#: La duración como la escribe YouTube Music: «3:45» o «1:02:03».
DURACION_YTMUSIC = re.compile(r"^(?:\d+:)?\d{1,2}:\d{2}$")

#: El lado de la carátula que se pide: el mismo que usa su web.
LADO_CARATULA_YTMUSIC = 544


def _pagina_ytmusic(trozo: dict) -> str:
    """Qué abre un trozo de texto de la fila: un artista, un álbum o nada."""
    destino = (trozo.get("navigationEndpoint") or {}).get("browseEndpoint") or {}
    musica = ((destino.get("browseEndpointContextSupportedConfigs") or {})
              .get("browseEndpointContextMusicConfig") or {})
    tipo = str(musica.get("pageType") or "")
    if not tipo and str(destino.get("browseId") or "").startswith("MPRE"):
        return "MUSIC_PAGE_TYPE_ALBUM"
    return tipo


def datos_ytmusic(fila: dict) -> dict:
    """Artista, álbum, duración y carátula de una fila de canciones de YouTube Music.

    El motor solo saca de cada fila el título y el enlace. Lo demás está en la
    segunda columna, en trozos separados por «•»: los artistas (unidos por
    «&» o comas), el álbum y la duración. La carátula es la del disco,
    cuadrada, y se pide más grande cambiando la medida de su dirección.
    """
    columnas = fila.get("flexColumns") or []
    trozos: list = []
    if len(columnas) > 1:
        columna = (columnas[1] or {}).get("musicResponsiveListItemFlexColumnRenderer") or {}
        trozos = (columna.get("text") or {}).get("runs") or []
    grupos: list[list[dict]] = [[]]
    for trozo in trozos:
        if str(trozo.get("text") or "").strip() == PUNTO_YTMUSIC:
            grupos.append([])
        else:
            grupos[-1].append(trozo)
    datos: dict = {}
    sin_enlace: list[str] = []
    for grupo in grupos:
        texto = "".join(str(t.get("text") or "") for t in grupo).strip()
        paginas = {_pagina_ytmusic(t) for t in grupo}
        if not texto:
            continue
        if "MUSIC_PAGE_TYPE_ALBUM" in paginas:
            datos.setdefault("album", texto)
        elif DURACION_YTMUSIC.match(texto):
            datos["duration"] = parse_timestamp(texto)
        elif "MUSIC_PAGE_TYPE_ARTIST" in paginas:
            datos.setdefault("artist", texto)
        else:
            sin_enlace.append(texto)
    # Hay artistas sin página propia: entonces son el primer trozo suelto.
    if "artist" not in datos and sin_enlace:
        datos["artist"] = sin_enlace[0]
    if "artist" in datos:
        datos["uploader"] = datos["artist"]
    miniaturas = (((fila.get("thumbnail") or {}).get("musicThumbnailRenderer") or {})
                  .get("thumbnail") or {}).get("thumbnails") or []
    validas = [m for m in miniaturas if isinstance(m, dict) and m.get("url")]
    if validas:
        mayor = max(validas, key=lambda m: m.get("width") or 0)
        lado = LADO_CARATULA_YTMUSIC
        grande = re.sub(r"=w\d+-h\d+", f"=w{lado}-h{lado}", str(mayor["url"]))
        datos["thumbnails"] = [{"url": grande, "width": lado, "height": lado}
                               if grande != mayor["url"] else mayor]
    return datos


@functools.cache
def _extractor_ytmusic():
    """El buscador de canciones de YouTube Music del motor, con artista y carátula.

    El del motor ya sabe pedir la sección de canciones sin cuenta; aquí solo
    se le añade a cada resultado lo que su web enseña y él no recoge. Si el
    motor cambiara el nombre del método (lleva una errata, «reponsive»), los
    resultados seguirían saliendo, solo que sin artista ni carátula.
    """
    try:
        from yt_dlp.extractor.youtube import YoutubeMusicSearchURLIE
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc

    class YoutubeMusicCancionesIE(YoutubeMusicSearchURLIE):
        IE_NAME = "youtube:music:canciones"

        def _music_reponsive_list_entry(self, renderer):
            entrada = super()._music_reponsive_list_entry(renderer)
            if entrada and entrada.get("ie_key") == "Youtube":
                entrada.update(datos_ytmusic(renderer))
            return entrada

    return YoutubeMusicCancionesIE


def _extraer(engine, url: str, **opciones):
    """extract_info, pero con el extractor propio donde hace falta."""
    if (partes := partir_episodio(url)) is not None:
        return _extraer_episodio(engine, *partes, **opciones)
    propios = (
        (ES_AUDIUS, _extractor_audius),
        (ES_JAMENDO, _extractor_jamendo),
        (ES_COMMONS, _extractor_commons),
        (ES_CCMIXTER, _extractor_ccmixter),
    )
    for patron, fabrica in propios:
        if patron.match(url):
            clase = fabrica()
            engine.add_info_extractor(clase())
            return engine.extract_info(url, ie_key=clase.ie_key(), **opciones)
    return engine.extract_info(url, **opciones)


def _pedir(direccion: str, fuente: str, cuerpo: bytes | None = None,
           cabeceras: dict[str, str] | None = None) -> bytes:
    """Pide algo a la API de una fuente. Un fallo se cuenta, no se esconde.

    HTTPException va aparte porque no hereda de OSError: una cabecera de más
    de 64 KB lanza LineTooLong (ccMixter repite el cuerpo entero en una), y
    un corte a mitad de respuesta, IncompleteRead. Sin capturarlas llegarían
    al usuario como un fallo sin traducir, que es justo lo que no puede pasar.
    """
    todas = {"User-Agent": "Mozilla/5.0 (descargador)", **(cabeceras or {})}
    if cuerpo is not None:
        todas["Content-Type"] = "application/json"
    try:
        with urlopen(Request(direccion, data=cuerpo, headers=todas), timeout=30) as respuesta:
            return respuesta.read()
    except (OSError, http.client.HTTPException) as exc:
        raise DownloadError(f"No se pudo buscar en {fuente}: {exc}") from exc


def _consultar(direccion: str, fuente: str, cuerpo: bytes | None = None,
               cabeceras: dict[str, str] | None = None) -> dict:
    """Pide un JSON a la API de una fuente."""
    crudo = _pedir(direccion, fuente, cuerpo, cabeceras)
    try:
        return json.loads(crudo.decode("utf-8"))
    except ValueError as exc:
        raise DownloadError(f"No se pudo buscar en {fuente}: {exc}") from exc


def cabecera_sin_perdida(ruta: Path) -> tuple[int, int] | None:
    """Frecuencia y bits reales de un FLAC o un WAV, leídos de su cabecera.

    Es lo que separa un CD (16 bits, 44,1 kHz) de un Hi-Res de verdad, y casi
    ninguna web lo dice al buscar (el Archive sí, con su «24bit Flac»): lo
    dice el archivo, una vez bajado.
    """
    try:
        with open(ruta, "rb") as archivo:
            cabeza = archivo.read(4096)
    except OSError:
        return None
    # FLAC: tras «fLaC» va siempre el bloque STREAMINFO. 20 bits de
    # frecuencia, 3 de canales y 5 de bits por muestra, en ese orden.
    if cabeza[:4] == b"fLaC" and len(cabeza) >= 42:
        info = cabeza[8:42]
        hz = (info[10] << 12) | (info[11] << 4) | (info[12] >> 4)
        bits = (((info[12] & 0x01) << 4) | (info[13] >> 4)) + 1
        return (hz, bits) if hz else None
    # WAV: se busca el trozo «fmt », que lleva la frecuencia y los bits.
    if cabeza[:4] == b"RIFF" and cabeza[8:12] == b"WAVE":
        i = 12
        while i + 8 <= len(cabeza):
            tamano = int.from_bytes(cabeza[i + 4:i + 8], "little")
            if cabeza[i:i + 4] == b"fmt " and i + 24 <= len(cabeza):
                hz = int.from_bytes(cabeza[i + 12:i + 16], "little")
                bits = int.from_bytes(cabeza[i + 22:i + 24], "little")
                return (hz, bits) if hz else None
            i += 8 + tamano + (tamano & 1)
    return None


def calidad_de_archivo(ruta: Path) -> AudioQuality | None:
    """La calidad real de un archivo de audio que ya está en el disco, o None.

    Sirve para lo que no se bajó con la app (música propia que se importa):
    nadie sabe de dónde salió, pero el archivo sí dice qué es. FLAC y WAV salen
    de su cabecera, que no pide nada más; el resto (MP3, M4A, Opus, Vorbis), de
    mutagen, que viene en la app y en la consola. Con un formato que no se sabe
    medir (o si falta mutagen) devuelve None y la canción se queda sin etiqueta
    de calidad, que es mejor que una inventada.
    """
    cabecera = cabecera_sin_perdida(ruta)
    if cabecera is not None:
        try:
            with open(ruta, "rb") as archivo:
                es_flac = archivo.read(4) == b"fLaC"
        except OSError:
            return None
        hz, bits = cabecera
        return AudioQuality("flac" if es_flac else "wav", hz=hz, bits=bits)
    try:
        import mutagen

        leido = mutagen.File(str(ruta))
    except Exception:
        return None
    info = getattr(leido, "info", None)
    if leido is None or info is None:
        return None
    clase = type(leido).__name__
    if clase == "MP4":
        # Un M4A es AAC, salvo el ALAC de Apple, que no pierde nada.
        codec = "alac" if str(getattr(info, "codec", "")).lower().startswith("alac") else "aac"
    else:
        codec = {"FLAC": "flac", "MP3": "mp3", "MP2": "mp3", "OggOpus": "opus", "OggVorbis": "vorbis",
                 "WAVE": "wav", "AIFF": "aiff"}.get(clase, "")
    if not codec:
        return None
    frecuencia = int(getattr(info, "sample_rate", 0) or 0) or None
    if codec in CODECS_SIN_PERDIDA:
        profundidad = int(getattr(info, "bits_per_sample", 0) or 0) or None
        return AudioQuality(codec, hz=frecuencia, bits=profundidad)
    bitrate = float(getattr(info, "bitrate", 0) or 0)
    return AudioQuality(codec, kbps=round(bitrate / 1000, 1) if bitrate else None, hz=frecuencia)


def mensaje_claro(error: Exception) -> str:
    """Convierte un fallo del motor en algo que se entienda."""
    crudo = str(error)
    plano = crudo.lower()
    for pista, explicacion in EXPLICACIONES:
        if pista in plano:
            return explicacion
    return f"No se pudo completar la descarga: {crudo}"


#: Cómo se reconoce cada CDN de carátulas y dónde va la medida en su dirección.
_PORTADA_APPLE = re.compile(
    r"^(https://[\w.-]*mzstatic\.com/image/thumb/.+)/\d+x\d+[a-z]*(?:-\d+)?\.(?:jpg|jpeg|png|webp)$")
_PORTADA_DEEZER = re.compile(
    r"^(https://[\w.-]*dzcdn\.net/images/(?:cover|artist)/([0-9a-f]{32}))/\d+x\d+-[^/]+$")
_PORTADA_BANDCAMP = re.compile(r"^(https://f\d+\.bcbits\.com/img/a?\d+)_\d+\.(?:jpg|png|gif)$")
_PORTADA_SOUNDCLOUD = re.compile(
    r"^(https://i\d*\.sndcdn\.com/.+)-(?:t\d+x\d+|large|crop|small|badge|tiny|mini|original)\.(jpg|png)$")
_PORTADA_YOUTUBE = re.compile(r"^https://i\d?\.ytimg\.com/vi(?:_webp)?/([\w-]{11})/\w+\.(?:jpg|webp)")
_PORTADA_CAA = re.compile(
    r"^(https://coverartarchive\.org/release(?:-group)?/[0-9a-f-]{36}/front)(?:-\d+)?$")
_PORTADA_GOOGLE = re.compile(r"^(https://lh\d\.googleusercontent\.com/[^=\s]+)=[^/]*$")
_PORTADA_JAMENDO = re.compile(r"^(https://usercontent\.jamendo\.com/?\?.*[?&]width=)\d+(.*)$")


def versiones_grandes(direccion: str, lado: int = LADO_PORTADA) -> list[str]:
    """La misma imagen en grande, de mayor a menor, según la CDN que la sirve.

    Cada web guarda varias medidas de la misma carátula y la medida va en la
    dirección: basta con cambiarla. Lo que no se reconoce da una lista vacía.

    - Apple redimensiona a cualquier medida, pero por encima del máster la
      agranda: pedir 1400 a un máster de 600 da 1400 falsos.
    - Deezer no pasa de 1900 (con más responde 403), y su md5 vacío es el
      hueco que pone cuando no hay carátula: eso no es una portada.
    - Bandcamp: «_10» es la de 1200 en JPEG. El «_0» es el original tal cual se
      subió, que puede ser un PNG con nombre .jpg y tumbar la conversión.
    - Del Cover Art Archive solo existen 250, 500 y 1200: otra medida da 404.
    """
    if m := _PORTADA_APPLE.match(direccion):
        return [f"{m[1]}/{lado}x{lado}bb.jpg"]
    if m := _PORTADA_DEEZER.match(direccion):
        if m[2] == DEEZER_SIN_PORTADA:
            return []
        n = min(lado, LADO_MAX_DEEZER)
        grande = f"{m[1]}/{n}x{n}-000000-80-0-0.jpg"
        return [grande] if grande == direccion else [grande, direccion]
    if m := _PORTADA_BANDCAMP.match(direccion):
        return [f"{m[1]}_10.jpg"]
    if m := _PORTADA_SOUNDCLOUD.match(direccion):
        return [f"{m[1]}-original.{m[2]}", f"{m[1]}-t500x500.jpg"]
    if m := _PORTADA_YOUTUBE.match(direccion):
        # «oar2» es la de proporción original: en los vídeos de disco (Topic)
        # da el cuadrado sin franjas. No la tiene ni un tercio de los vídeos;
        # el motor prueba la siguiente si responde 404.
        return [f"https://i.ytimg.com/vi/{m[1]}/oar2.jpg",
                f"https://i.ytimg.com/vi/{m[1]}/maxresdefault.jpg"]
    if m := _PORTADA_CAA.match(direccion):
        return [f"{m[1]}-1200", f"{m[1]}-500"]
    if m := _PORTADA_GOOGLE.match(direccion):
        return [f"{m[1]}=w{lado}-h{lado}-l90-rj"]
    if m := _PORTADA_JAMENDO.match(direccion):
        return [f"{m[1]}{min(lado, LADO_MAX_JAMENDO)}{m[2]}"]
    return []


def con_miniaturas_grandes(info: dict, lado: int = LADO_PORTADA) -> dict:
    """La ficha con las versiones grandes de sus miniaturas por delante.

    El motor baja la miniatura de más preferencia y, si responde 404, pasa a
    la siguiente: así se prueba primero la grande y, si no existe, se queda la
    de siempre, sin más coste que una petición. SoundCloud no se toca: el motor
    ya elige su original y comprueba la extensión.

    Cada candidata hereda la extensión y las cabeceras de la miniatura de la que
    sale. Una dirección sin extensión (la de Jamendo) se guardaría con un nombre
    que FFmpeg no sabe leer.
    """
    miniaturas = [m for m in (info.get("thumbnails") or []) if isinstance(m, dict) and m.get("url")]
    if not miniaturas and info.get("thumbnail"):
        miniaturas = [{"url": str(info["thumbnail"])}]
    if not miniaturas:
        return info
    tope = max((m.get("preference") or 0) for m in miniaturas)
    vistas = {str(m["url"]) for m in miniaturas}
    nuevas: list[dict] = []
    for miniatura in miniaturas:
        origen = str(miniatura["url"])
        if "sndcdn.com" in origen:
            continue
        for direccion in versiones_grandes(origen, lado):
            if direccion in vistas:
                continue
            vistas.add(direccion)
            nueva: dict = {
                "url": direccion,
                "id": f"grande-{len(nuevas)}",
                "preference": tope + 100 - len(nuevas),
            }
            ruta = urlparse(direccion).path.lower()
            if ruta.endswith(".jpg"):
                nueva["ext"] = "jpg"
            else:
                # Las CDN sin extensión en la dirección sirven JPEG (el CAA y
                # Google con «-rj»); la de Jamendo la averiguó el motor.
                nueva["ext"] = miniatura.get("ext") or "jpg"
            if miniatura.get("http_headers"):
                nueva["http_headers"] = miniatura["http_headers"]
            nuevas.append(nueva)
    if not nuevas:
        return info
    grande = {k: v for k, v in info.items() if k != "thumbnail"}
    grande["thumbnails"] = miniaturas + nuevas
    return grande


def incrusta_caratula(audio_only: bool) -> bool:
    """Indica si la carátula puede incrustarse sin abortar el postprocesado.

    En audio se resuelve con mutagen o con FFmpeg. En video el contenedor puede
    acabar siendo MKV, y ahí yt-dlp necesita ffprobe, que no acompaña a
    imageio-ffmpeg; sin él se omite la carátula en lugar de perder la descarga.
    """
    return audio_only or bool(shutil.which("ffprobe"))


class YtDlpDownloader:
    def __init__(
        self,
        on_progress: Callable[[DownloadProgress], None] | None = None,
        registro: object | None = None,
        cookies: str | None = None,
    ):
        self._on_progress = on_progress
        #: Archivo de cookies en formato Netscape, cuando hace falta.
        #:
        #: No es para iniciar sesión: hay webs que sirven un muro anti-robots
        #: a quien no llega con las cookies que dan a cualquier visitante.
        self._cookies = cookies
        #: Receptor opcional del log detallado del motor (debug/warning/error).
        #: Sirve para diagnosticar fallos donde no hay consola, como el móvil.
        self._registro = registro

    # -- consulta ---------------------------------------------------------
    def inspect(self, request: DownloadRequest) -> VideoInfo:
        YoutubeDL, YoutubeDLError, _ = _cargar_motor()
        opciones = {
            "noplaylist": True,
            "quiet": True,
            "no_warnings": True,
            "color": "no_color",
            "socket_timeout": 30,
            "js_runtimes": _runtimes_js(),
        }
        try:
            with YoutubeDL(opciones) as engine:
                info = _extraer(engine, request.url, download=False)
            if not info:
                raise DownloadError("No se obtuvo información. Comprueba la URL.")
            if info.get("_type") in {"playlist", "multi_video"}:
                raise DownloadError("Pasa la URL de un video individual, no de una lista o canal.")
            return VideoInfo(
                title=info.get("title") or "(sin título)",
                uploader=info.get("uploader") or info.get("channel"),
                duration=info.get("duration"),
                formats=tuple(self._formato(f) for f in (info.get("formats") or [])),
            )
        except (YoutubeDLError, OSError, RuntimeError) as exc:
            raise DownloadError(f"No se pudo consultar el video: {exc}") from exc

    def quality(self, request: DownloadRequest) -> AudioQuality:
        """Qué audio se bajaría de verdad, sin bajarlo.

        Elige con la misma selección de formato que la descarga, así que dice
        exactamente lo que va a llegar. De paso comprueba que se pueda bajar:
        un tema con DRM o retirado falla aquí, antes de empezar, y no a mitad.
        """
        YoutubeDL, YoutubeDLError, _ = _cargar_motor()
        opciones = {
            "noplaylist": True,
            "quiet": True,
            "no_warnings": True,
            "color": "no_color",
            "socket_timeout": 30,
            "js_runtimes": _runtimes_js(),
            "format": self._seleccion_formato(request.options),
        }
        try:
            with YoutubeDL(opciones) as engine:
                info = _extraer(engine, request.url, download=False)
        except (YoutubeDLError, OSError, RuntimeError) as exc:
            raise DownloadError(mensaje_claro(exc)) from exc
        if not info:
            raise DownloadError("No se obtuvo información. Comprueba la URL.")
        if info.get("_type") in {"playlist", "multi_video"}:
            raise DownloadError("Pasa la URL de un video individual, no de una lista o canal.")
        return calidad_de(info)

    # -- reproduccion directa ---------------------------------------------
    def stream(self, request: DownloadRequest) -> PlaybackSource:
        """Devuelve una pista que puede sonar ya, sin bajar el archivo."""
        YoutubeDL, YoutubeDLError, _ = _cargar_motor()
        opciones = {
            "quiet": True,
            "no_warnings": True,
            "noplaylist": True,
            "color": "no_color",
            "socket_timeout": 30,
            "js_runtimes": _runtimes_js(),
        }
        if self._registro is not None:
            opciones |= {"logger": self._registro, "verbose": True}
        try:
            # Sin procesar: la pista la elige _elegir_pista sobre la lista
            # completa, así que la selección de formato de yt-dlp sobra, y
            # cuando no logra satisfacerla aborta la extracción entera.
            with YoutubeDL(opciones) as engine:
                info = _extraer(engine, request.url, download=False, process=False)
            if not info:
                raise DownloadError("No se obtuvo nada que reproducir.")
            pista = self._elegir_pista(info, request.options.audio_only)
            cabeceras = tuple((k, str(v)) for k, v in (pista.get("http_headers") or {}).items())
            return PlaybackSource(
                url=str(pista["url"]),
                headers=cabeceras,
                title=info.get("title") or "",
            )
        except (YoutubeDLError, OSError, RuntimeError) as exc:
            raise DownloadError(f"No se pudo preparar la reproducción: {exc}") from exc

    @staticmethod
    def _elegir_pista(info: dict, audio_only: bool) -> dict:
        """Escoge un único flujo reproducible entre todos los formatos.

        Para video se prefiere el manifiesto HLS: YouTube ya casi nunca ofrece
        un formato con imagen y sonido juntos, y el manifiesto los combina para
        que los resuelva el propio reproductor. Si no lo hay, se busca un
        formato combinado y, como último recurso, se cae al audio: mejor oírlo
        que no obtener nada.
        """
        formatos = info.get("formats") or []
        if not audio_only:
            for formato in formatos:
                if formato.get("manifest_url"):
                    return {
                        "url": formato["manifest_url"],
                        "http_headers": formato.get("http_headers"),
                    }
            combinados = [
                f for f in formatos
                if f.get("url")
                and f.get("vcodec") not in (None, "none")
                and f.get("acodec") not in (None, "none")
            ]
            if combinados:
                return max(combinados, key=lambda f: f.get("height") or 0)

        # Sin procesar, los formatos de los extractores propios (Audius,
        # Jamendo, Commons, ccMixter) no dicen su protocolo, porque eso lo
        # rellena el motor al procesar. Entonces manda la propia dirección.
        audios = [
            f for f in formatos
            if f.get("url")
            and f.get("acodec") not in (None, "none")
            and f.get("vcodec") in (None, "none")
            and str(f.get("protocol") or f["url"]).startswith("http")
        ]
        if audios:
            return max(audios, key=lambda f: f.get("abr") or 0)
        if info.get("url"):
            return info
        raise DownloadError("Este video no ofrece una pista reproducible directa.")

    # -- busqueda ---------------------------------------------------------
    def search(self, query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca por texto en YouTube y devuelve resultados con su URL.

        Usa extraccion plana: solo interesan titulo, autor y duracion para
        pintar la lista, y pedir la ficha completa de cada resultado seria
        lentisimo. Esta es la unica ruta del adaptador que acepta una lista,
        porque una busqueda es precisamente eso.
        """
        # Las que tienen API propia; las demás van por el buscador del motor.
        propias: dict[str, Callable[[SearchQuery], tuple[VideoInfo, ...]]] = {
            "ytmusic": self._buscar_en_ytmusic,
            "archive": self._buscar_en_archive,
            "audius": self._buscar_en_audius,
            "bandcamp": self._buscar_en_bandcamp,
            "jamendo": self._buscar_en_jamendo,
            "commons": self._buscar_en_commons,
            "ccmixter": self._buscar_en_ccmixter,
            "hearthis": self._buscar_en_hearthis,
            "podcasts": self._buscar_podcasts,
        }
        if query.source in propias:
            return propias[query.source](query)

        YoutubeDL, YoutubeDLError, _ = _cargar_motor()
        opciones = {
            "quiet": True,
            "no_warnings": True,
            "color": "no_color",
            "socket_timeout": 30,
            "js_runtimes": _runtimes_js(),
            "extract_flat": "in_playlist",
        }
        prefijo = PREFIJOS_BUSQUEDA[query.source]
        try:
            with YoutubeDL(opciones) as engine:
                info = engine.extract_info(
                    f"{prefijo}{query.limit}:{query.text}", download=False)
            entradas = (info or {}).get("entries") or []
            return tuple(self._resultado(e) for e in entradas if e)
        except (YoutubeDLError, OSError, RuntimeError) as exc:
            raise DownloadError(f"No se pudo buscar: {exc}") from exc

    def _buscar_en_ytmusic(self, query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca solo canciones en YouTube Music, sin cuenta.

        Son las pistas oficiales del catálogo: título limpio, el artista de
        verdad y la carátula cuadrada del disco, en vez de un vídeo con el
        título lleno de coletillas. El sonido es el mismo que en YouTube.
        """
        YoutubeDL, YoutubeDLError, _ = _cargar_motor()
        clase = _extractor_ytmusic()
        opciones = {
            "quiet": True,
            "no_warnings": True,
            "color": "no_color",
            "socket_timeout": 30,
            "js_runtimes": _runtimes_js(),
            "extract_flat": "in_playlist",
            # Los resultados llegan por páginas; con esto se piden solo las
            # que hacen falta.
            "playlistend": query.limit,
        }
        direccion = f"{BUSCADOR_YTMUSIC}?{urlencode({'q': query.text})}#songs"
        try:
            with YoutubeDL(opciones) as engine:
                engine.add_info_extractor(clase())
                info = engine.extract_info(direccion, ie_key=clase.ie_key(), download=False)
            entradas = (info or {}).get("entries") or []
            return tuple(self._resultado(e) for e in entradas if e)[:query.limit]
        except (YoutubeDLError, OSError, RuntimeError) as exc:
            # Sin el texto crudo del motor: llega en inglés y pide «reportar»
            # cosas al usuario. Lo conocido se explica; lo demás, en llano.
            explicacion = mensaje_claro(exc)
            if explicacion.startswith("No se pudo completar la descarga"):
                explicacion = "No se pudo buscar en YouTube Music. Comprueba la conexión y prueba de nuevo."
            raise DownloadError(explicacion) from exc

    @staticmethod
    def _buscar_en_audius(query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca en Audius, donde los artistas suben su música tal cual.

        Su API es pública y sin clave, y ya dice aquí la calidad de cada pista:
        todo lo que se puede escuchar va a 320 kb/s, y cuando el artista deja
        bajar el original suele ser un WAV sin pérdida. Lo que es de pago o
        está restringido se descarta, porque no se podría bajar.
        """
        direccion = f"{AUDIUS_API}/tracks/search?" + urlencode(
            {"query": query.text, "app_name": APP_AUDIUS, "limit": query.limit})
        resultados = []
        for pista in _consultar(direccion, "Audius").get("data") or []:
            calidad = calidad_audius(pista)
            if calidad is None or not pista.get("permalink"):
                continue
            resultados.append(VideoInfo(
                title=pista.get("title") or "(sin título)",
                uploader=(pista.get("user") or {}).get("name"),
                duration=pista.get("duration"),
                url=f"https://audius.co{pista['permalink']}",
                thumbnail=(pista.get("artwork") or {}).get("480x480") or "",
                quality=calidad,
            ))
        return tuple(resultados)

    @staticmethod
    def _buscar_en_bandcamp(query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca canciones en Bandcamp con el buscador de su propia web.

        Allí lo normal es escuchar a 128 kb/s y pagar por el FLAC, pero hay
        artistas que lo regalan, y entonces el motor baja el original sin
        pérdida. Cuál es cuál solo se sabe comprobándolo: aquí no se promete.
        """
        cuerpo = json.dumps({
            "search_text": query.text,
            "search_filter": "t",
            "full_page": False,
            "fan_id": None,
        }).encode()
        datos = _consultar(BUSCADOR_BANDCAMP, "Bandcamp", cuerpo)
        resultados = (datos.get("auto") or {}).get("results") or []
        return tuple(
            VideoInfo(
                title=r.get("name") or "(sin título)",
                uploader=r.get("band_name"),
                url=r["item_url_path"],
                thumbnail=r.get("img") or "",
            )
            for r in resultados[:query.limit]
            if r.get("item_url_path")
        )

    @staticmethod
    def _buscar_en_jamendo(query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca en Jamendo, que tiene el FLAC de lo que el artista deja bajar.

        Se piden más pistas de las que se enseñan porque las que no se pueden
        descargar se descartan. La descarga la hace el motor con su extractor
        de Jamendo, que ya ordena el FLAC como el mejor formato.
        """
        clave = clave_jamendo()
        if clave is None:
            raise DownloadError(
                "Falta la clave de Jamendo. Sácala gratis en devportal.jamendo.com y "
                f"ponla en la variable {VARIABLE_JAMENDO} o en descargador/clave_jamendo.txt.")
        direccion = f"{JAMENDO_API}/tracks/?" + urlencode({
            "client_id": clave,
            "format": "json",
            "search": query.text,
            "limit": min(query.limit * 3, 200),
            # Las dos: con solo la de descarga, la API ha devuelto alguna
            # vez cero resultados para una búsqueda que sí los tiene.
            "audioformat": "flac",
            "audiodlformat": "flac",
            "imagesize": 300,
        })
        datos = _consultar(direccion, "Jamendo")
        cabecera = datos.get("headers") or {}
        if cabecera.get("status") == "failed":
            raise DownloadError(
                f"Jamendo rechazó la búsqueda: {cabecera.get('error_message') or 'clave no válida'}.")
        resultados = []
        for pista in datos.get("results") or []:
            calidad = calidad_jamendo(pista)
            if calidad is None or not pista.get("id"):
                continue
            resultados.append(VideoInfo(
                title=pista.get("name") or "(sin título)",
                uploader=pista.get("artist_name"),
                duration=pista.get("duration"),
                url=f"https://www.jamendo.com/track/{pista['id']}",
                thumbnail=pista.get("image") or pista.get("album_image") or "",
                quality=calidad,
            ))
        return tuple(resultados[:query.limit])

    @staticmethod
    def _buscar_en_commons(query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca grabaciones en Wikimedia Commons: clásica, folk, discos antiguos.

        Todo lo de allí lleva su licencia declarada, y se baja el archivo que
        se subió, que a veces es un FLAC o un WAV. Se piden de más porque casi
        todo el audio de Commons son pronunciaciones, y esas se descartan.
        """
        direccion = API_COMMONS + "?" + urlencode({
            "action": "query",
            "format": "json",
            "formatversion": 2,
            "generator": "search",
            # El espacio de nombres de los archivos («File:»).
            "gsrnamespace": 6,
            "gsrlimit": min(query.limit * 3, 50),
            # filesize va en KB: de 300 KB, que menos es un efecto, a 600 MB.
            "gsrsearch": f"{query.text} filetype:audio filesize:300,600000",
            "prop": "imageinfo",
            "iiprop": "url|size|mime|extmetadata",
            "iiextmetadatafilter": "LicenseShortName|Artist|ObjectName|Categories",
        })
        datos = _consultar(direccion, "Commons", cabeceras={"User-Agent": AGENTE_COMMONS})
        # MediaWiki responde 200 con {"error": ...} si la consulta falla (límite
        # de peticiones, «maxlag»): sin esto se veía como «nada encontrado».
        if isinstance(datos.get("error"), dict):
            motivo = datos["error"].get("info") or "error de la API"
            raise DownloadError(f"No se pudo buscar en Commons: {motivo}")
        # Con «generator» las páginas no llegan en orden de relevancia: lo dice «index».
        paginas = sorted((datos.get("query") or {}).get("pages") or [],
                         key=lambda p: p.get("index") or 0)
        resultados = [r for r in map(resultado_commons, paginas) if r is not None]
        return tuple(resultados[:query.limit])

    @staticmethod
    def _buscar_en_ccmixter(query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca en ccMixter: remixes, a cappellas e instrumentales libres.

        La canción llega en MP3 de 192 a 320 kb/s, más que YouTube, y todo
        lleva licencia Creative Commons. La calidad se calcula ya aquí con lo
        que dice su API, sin pedir nada más.
        """
        texto = re.sub(r"\s+", " ", COMILLAS_SUELTAS.sub(" ", query.text)).strip()
        if not texto:
            raise DownloadError("Escribe algo que buscar en ccMixter.")
        limite = min(query.limit, LIMITE_CCMIXTER)
        while True:
            direccion = API_CCMIXTER + "?" + urlencode({
                "f": "json", "datasource": "uploads", "search": texto,
                "search_type": "any", "sort": "rank", "limit": limite,
            })
            try:
                crudo = _pedir(direccion, "ccMixter", cabeceras=CABECERAS_CCMIXTER)
                break
            except DownloadError as exc:
                # Si aun así la cabecera repetida no cabe, se pide la mitad.
                if not isinstance(exc.__cause__, http.client.LineTooLong) or limite == 1:
                    raise
                limite //= 2
        try:
            subidas = json_ccmixter(crudo.decode("utf-8", errors="replace"))
        except ValueError as exc:
            raise DownloadError(f"ccMixter respondió algo que no se entiende: {exc}") from exc
        resultados = []
        for subida in subidas if isinstance(subidas, list) else []:
            if not isinstance(subida, dict):
                continue
            archivo, pagina = archivo_ccmixter(subida), pagina_ccmixter(subida)
            if archivo is None or pagina is None:
                continue
            resultados.append(VideoInfo(
                title=str(subida.get("upload_name") or "(sin título)"),
                uploader=subida.get("user_real_name") or subida.get("user_name"),
                duration=segundos_ccmixter((archivo.get("file_format_info") or {}).get("ps")),
                url=pagina,
                quality=calidad_ccmixter(archivo),
            ))
        return tuple(resultados[:query.limit])

    @staticmethod
    def _buscar_en_hearthis(query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca en hearthis.at: sesiones de DJ, mezclas y temas propios.

        Medido: la mayoría se escucha en MP3, y algunas traen el archivo que
        subió el artista para bajarlo (M4A, WAV...). Cuál es cuál lo decide el
        motor al bajar, así que aquí no se promete calidad.
        """
        datos = _consultar(BUSCADOR_HEARTHIS + "?" + urlencode(
            {"t": query.text, "page": 1, "count": query.limit}), "hearthis.at")
        pistas: list = datos if isinstance(datos, list) else []
        return tuple(
            VideoInfo(
                title=str(p.get("title") or "(sin título)"),
                uploader=(p.get("user") or {}).get("username"),
                duration=int(p["duration"]) if str(p.get("duration") or "").isdigit() else None,
                url=str(p["permalink_url"]),
                thumbnail=str(p.get("artwork_url") or p.get("thumb") or ""),
            )
            for p in pistas[:query.limit]
            if p.get("permalink_url")
        )

    @staticmethod
    def _buscar_podcasts(query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca programas en el directorio de podcasts de Apple.

        Cada resultado es un programa y su URL es el RSS: abrirlo como lista
        trae los episodios, y cada episodio se baja como cualquier audio.
        """
        datos = _consultar(BUSCADOR_PODCASTS + "?" + urlencode({
            "term": query.text, "media": "podcast", "entity": "podcast", "limit": query.limit,
        }), "el directorio de podcasts")
        return tuple(
            VideoInfo(
                title=str(p.get("collectionName") or "(sin título)"),
                uploader=p.get("artistName"),
                url=str(p["feedUrl"]),
                thumbnail=str(p.get("artworkUrl600") or p.get("artworkUrl100") or ""),
            )
            for p in datos.get("results") or []
            if p.get("feedUrl")
        )

    @staticmethod
    def _buscar_en_archive(query: SearchQuery) -> tuple[VideoInfo, ...]:
        """Busca grabaciones con audio sin pérdida en el Internet Archive.

        No pasa por el motor porque este no trae buscador para esa web: se le
        pregunta a su propia API y se arman las direcciones. Cada resultado es
        un concierto o un disco entero, no una canción, de ahí que la fuente
        figure en FUENTES_DE_LISTAS.
        """
        # Se busca en el título y en el intérprete, no en todo el registro: a
        # campo abierto salían conciertos de otros grupos solo porque la ficha
        # mencionaba de pasada lo que se pedía. Los caracteres que Lucene usa
        # como operadores se quitan para que el texto no cambie la consulta.
        texto = re.sub(r'["\+\-!(){}\[\]^~*?:/]', " ", query.text).strip()
        if not texto:
            raise DownloadError("Escribe algo que buscar en el Archive.")
        colecciones = " OR ".join(COLECCIONES_ARCHIVE)
        licencias = " OR ".join(f"licenseurl:*{licencia}*" for licencia in LICENCIAS_ARCHIVE)
        formatos = " OR ".join(f"format:{formato}" for formato in FORMATOS_ARCHIVE)
        consulta = (
            # Los conciertos de «etree» no son «audio» para el Archive, sino
            # «etree»: sin nombrarlo, se quedaría fuera la colección entera.
            f"mediatype:(audio OR etree) AND ({formatos}) "
            f"AND (collection:({colecciones}) OR {licencias}) "
            f"AND (title:({texto}) OR creator:({texto}))"
        )
        direccion = "https://archive.org/advancedsearch.php?" + urlencode(
            {
                "q": consulta,
                # doseq para que los campos viajen como «fl[]» repetido, que
                # es como los pide su API. «format» dice si hay 24 bits.
                "fl[]": ["identifier", "title", "creator", "format"],
                "rows": query.limit,
                "output": "json",
            },
            doseq=True,
        )
        datos = _consultar(direccion, "el Archive", cabeceras={"User-Agent": "descargador"})
        documentos = (datos.get("response") or {}).get("docs") or []
        return tuple(
            VideoInfo(
                title=str(doc.get("title") or doc["identifier"]),
                uploader=str(doc.get("creator") or ""),
                url=f"https://archive.org/details/{doc['identifier']}",
                quality=calidad_archive(doc.get("format")),
            )
            for doc in documentos
            if doc.get("identifier")
        )

    def playlist(self, url: str) -> Playlist:
        """Lee una lista de reproducción entera sin descargar nada.

        Es la misma extracción plana que la búsqueda: solo hacen falta título,
        autor y URL de cada pista. Aquí sí se acepta una lista, claro.
        """
        YoutubeDL, YoutubeDLError, _ = _cargar_motor()
        opciones = {
            "quiet": True,
            "no_warnings": True,
            "color": "no_color",
            "socket_timeout": 30,
            "js_runtimes": _runtimes_js(),
            "extract_flat": "in_playlist",
            # Un canal entero puede traer miles; con esto la espera es razonable.
            "playlistend": 200,
        }
        try:
            with YoutubeDL(opciones) as engine:
                info = engine.extract_info(url, download=False)
            entradas = (info or {}).get("entries")
            if entradas is None:
                raise DownloadError("Ese enlace no es una lista de reproducción.")
            # Lo que el motor solo entiende como una lista suelta de archivos
            # (el RSS de un podcast) se baja desde la lista, para no perder
            # el título de cada episodio.
            desde_lista = (info or {}).get("extractor_key") == "Generic"
            del_archive = (info or {}).get("extractor_key") == "ArchiveOrg"

            def pista(e: dict) -> VideoInfo:
                if desde_lista and e.get("url"):
                    return replace(self._resultado(e), url=enlace_de_episodio(url, e["url"]))
                if del_archive and "/" in str(e.get("id") or ""):
                    # Cada pista trae la página del álbum entero como su
                    # dirección, y bajarla pedía el concierto completo (que se
                    # rechaza por ser una lista). La de la pista suelta es
                    # «details/<álbum>/<archivo>», y el motor la entiende.
                    return replace(self._resultado(e), url=enlace_de_archive(str(e["id"])))
                return self._resultado(e)

            return Playlist(
                title=(info or {}).get("title") or "Lista importada",
                items=tuple(pista(e) for e in entradas if e),
            )
        except (YoutubeDLError, OSError, RuntimeError) as exc:
            raise DownloadError(f"No se pudo leer la lista: {exc}") from exc

    @staticmethod
    def _resultado(datos: dict) -> VideoInfo:
        identificador = datos.get("id") or ""
        return VideoInfo(
            title=datos.get("title") or "(sin título)",
            uploader=datos.get("uploader") or datos.get("channel"),
            duration=datos.get("duration"),
            # webpage_url primero: SoundCloud pone en «url» la de su API, que no
            # sirve para volver a la pista. YouTube lo deja vacío y usa «url».
            url=(datos.get("webpage_url") or datos.get("url")
                 or f"https://www.youtube.com/watch?v={identificador}"),
            thumbnail=YtDlpDownloader._miniatura(datos),
        )

    @staticmethod
    def _miniatura(datos: dict) -> str:
        """La miniatura mas grande que ofrezca la entrada."""
        candidatas = [m for m in (datos.get("thumbnails") or []) if m.get("url")]
        if candidatas:
            mejor = max(candidatas, key=lambda m: (m.get("width") or 0) * (m.get("height") or 0))
            return str(mejor["url"])
        return str(datos.get("thumbnail") or "")

    @staticmethod
    def _formato(datos: dict) -> MediaFormat:
        alto = datos.get("height")
        return MediaFormat(
            format_id=datos.get("format_id") or "",
            ext=datos.get("ext") or "",
            resolution=datos.get("resolution") or (f"{alto}p" if alto else "solo audio"),
            filesize=datos.get("filesize") or datos.get("filesize_approx"),
            note=datos.get("format_note") or "",
        )

    # -- descarga ---------------------------------------------------------
    def download(self, request: DownloadRequest) -> DownloadResult:
        """Descarga reintentando los fallos pasajeros del servidor.

        yt-dlp solo reintenta errores 5xx: un 403 aborta. Pero YouTube devuelve
        403 de vez en cuando cuando la URL del stream rota, y eso tiraba la
        descarga entera. Reintentar desde el principio vuelve a extraer la URL,
        y lo ya bajado se conserva porque continuedl esta activo.
        """
        ultimo: DownloadError | None = None
        for intento in range(INTENTOS_TRANSITORIOS):
            try:
                return self._intentar(request)
            except DownloadError as exc:
                ultimo = exc
                if intento == INTENTOS_TRANSITORIOS - 1 or not _es_transitorio(exc):
                    raise
        raise ultimo if ultimo else DownloadError("No se pudo completar la descarga.")

    def _intentar(self, request: DownloadRequest) -> DownloadResult:
        YoutubeDL, YoutubeDLError, download_range_func = _cargar_motor()
        opts = request.options
        archivos: list[Path] = []
        capitulos: list[dict] = []

        def terminado(nombre):
            if nombre:
                archivos.append(Path(nombre).resolve())

        def partido(datos):
            # Los capítulos ya partidos, cada uno con la ruta de su archivo.
            if datos.get("status") == "finished" and datos.get("postprocessor") == "SplitChapters":
                capitulos.extend((datos.get("info_dict") or {}).get("chapters") or [])

        try:
            destino = request.destination.expanduser().resolve()
            if opts.audio_only:
                destino = destino / "audio"
            destino.mkdir(parents=True, exist_ok=True)
            ffmpeg = _preparar_ffmpeg()
            caratula = incrusta_caratula(opts.audio_only)
            options = {
                "paths": {"home": str(destino)},
                "outtmpl": {"default": "%(title).120B [%(id)s].%(ext)s", "chapter": PLANTILLA_CAPITULO},
                "windowsfilenames": True,
                "format": self._seleccion_formato(opts),
                "ffmpeg_location": ffmpeg,
                "merge_output_format": "mp4" if opts.prefer_mp4 else "mp4/mkv",
                "noplaylist": True,
                "match_filter": self._single_video,
                "continuedl": True,
                "overwrites": False,
                "retries": 5,
                # Lo que llega en trozos (HLS de SoundCloud, el original de
                # Audius) se pide en varias conexiones a la vez.
                "concurrent_fragment_downloads": CONEXIONES_PARALELAS,
                "fragment_retries": 5,
                "skip_unavailable_fragments": False,
                "socket_timeout": 30,
                "color": "no_color",
                "post_hooks": [terminado],
                "postprocessor_hooks": [partido],
                "postprocessors": self._postprocesadores(opts, caratula),
                "postprocessor_args": self._argumentos_postproceso(opts),
                "writethumbnail": caratula,
                "js_runtimes": _runtimes_js(),
            }
            if opts.subtitles:
                options |= {
                    "writesubtitles": True,
                    "writeautomaticsub": True,
                    "subtitleslangs": list(opts.subtitles),
                }
            if opts.section:
                options["download_ranges"] = download_range_func([], [opts.section])
                options["force_keyframes_at_cuts"] = True
            if opts.use_archive:
                options["download_archive"] = str(destino / ".descargadas.txt")
            if self._on_progress is not None:
                options |= {"progress_hooks": [self._notificar], "noprogress": True, "quiet": True}
            if self._registro is not None:
                options |= {"logger": self._registro, "verbose": True}
            if self._cookies:
                options["cookiefile"] = self._cookies

            with YoutubeDL(options) as engine:
                if caratula:
                    # Antes de que nadie la lea: FFmpeg la abre por su extensión.
                    engine.add_post_processor(_corrector_de_miniaturas(), when="before_dl")
                info = _extraer(engine, request.url, download=False, process=False)
                if info and info.get("_type") in {"playlist", "multi_video"}:
                    raise DownloadError("Pasa la URL de un video individual, no de una lista o canal.")
                if info and caratula and opts.audio_only and info.get("_type", "video") == "video":
                    # La carátula grande por delante: si no existe, el motor
                    # sigue con la de siempre.
                    info = con_miniaturas_grandes(info)
                procesado = engine.process_ie_result(info, download=True) if info else None
            existentes = tuple(dict.fromkeys(p for p in archivos if p.is_file()))
            if opts.split_chapters:
                existentes = self._quedarse_con_capitulos(existentes, capitulos, procesado or {})
            if not existentes:
                if opts.use_archive:
                    # Ya figuraba en el registro: se omite, no es un fallo.
                    return DownloadResult(())
                raise DownloadError("No se obtuvo ningún archivo. Comprueba la URL.")
            return DownloadResult(existentes, quality=self._calidad_bajada(procesado, existentes))
        except (YoutubeDLError, OSError, RuntimeError) as exc:
            raise DownloadError(mensaje_claro(exc)) from exc

    @staticmethod
    def _quedarse_con_capitulos(
        enteros: tuple[Path, ...], capitulos: list[dict], info: dict,
    ) -> tuple[Path, ...]:
        """Cambia el archivo entero por sus pistas, ya con su nombre de tema.

        yt-dlp parte el audio pero deja en cada trozo las etiquetas del
        entero: todas se llamarían como el álbum. Aquí cada una recibe su
        título, el artista, el álbum y su número. Con uno o ningún capítulo no
        hay nada que partir y se queda el entero.
        """
        # yt-dlp avisa de que terminó más de una vez: cada ruta, una sola.
        rutas = dict.fromkeys(
            str(c["filepath"]) for c in capitulos if c.get("filepath") and Path(c["filepath"]).is_file())
        titulos = {str(c.get("filepath")): c.get("title") for c in capitulos}
        if len(rutas) < 2:
            return enteros
        artista = str(info.get("artist") or info.get("uploader") or "")
        album = str(info.get("album") or info.get("track") or info.get("title") or "")
        pistas: list[Path] = []
        for numero, camino in enumerate(rutas, start=1):
            ruta = Path(camino).resolve()
            temporal = ruta.with_name(f"etiquetando-{numero}{ruta.suffix}")
            try:
                escribir_etiquetas(ruta, temporal, titulo=str(titulos.get(camino) or ruta.stem),
                                   artista=artista, album=album, pista=numero, sin_capitulos=True)
                temporal.replace(ruta)
            except DownloadError:
                # Sin etiquetas la pista se oye igual: mejor eso que perderla.
                temporal.unlink(missing_ok=True)
            pistas.append(ruta)
        for entero in enteros:
            if entero not in pistas:
                entero.unlink(missing_ok=True)
        return tuple(pistas)

    @staticmethod
    def _calidad_bajada(info: dict | None, archivos: tuple[Path, ...] = ()) -> AudioQuality | None:
        """Lo que llegó, para poder decirlo luego. Sin ello no se pierde nada.

        Si llegó sin pérdida y se guardó así, se completa con los bits y la
        frecuencia del propio archivo: la web no los dice, el archivo sí.
        """
        if not info:
            return None
        try:
            calidad = calidad_de(info)
        except DownloadError:
            return None
        if calidad.lossless:
            for archivo in archivos:
                cabecera = cabecera_sin_perdida(archivo)
                if cabecera:
                    return replace(calidad, hz=cabecera[0], bits=cabecera[1])
        return calidad

    @staticmethod
    def _seleccion_formato(opts: DownloadOptions) -> str:
        if opts.audio_only:
            if opts.audio_format in FORMATOS_SIN_PERDIDA:
                return "ba/b"
            if opts.max_audio_kbps:
                # Lo mejor que quepa, sin pérdida solo si no hay otra cosa; el «?»
                # deja pasar lo que no dice su bitrate. Si nada cabe, «wa» es lo
                # más flaco: mejor algo que un «formato no disponible».
                tope = f"[abr<=?{opts.max_audio_kbps}]"
                return f"ba{tope}[acodec!~='^(flac|alac|wav|aiff|pcm)']/ba{tope}/wa/b"
            # Para un MP3 no hace falta bajar el WAV original de 70 MB y
            # convertirlo: si hay un origen comprimido, se usa ese. En Audius,
            # su MP3 a 320 pesa una séptima parte y se copia sin reconvertir.
            return "ba[acodec!~='^(flac|alac|wav|aiff|pcm)']/ba/b"
        # El «?» del tope es lo que evita descartar un formato solo porque no
        # diga su altura. Instagram y compañía sirven MP4 sin metadatos, y con
        # el filtro estricto se quedaban fuera los únicos que servían.
        alto = f"[height<=?{opts.quality}]" if opts.quality else ""
        general = f"bv*{alto}+ba/b{alto}" if alto else "bv*+ba/b"
        # Y sin una rama sin condiciones al final, el tope puede dejarlas todas
        # vacías y yt-dlp aborta con «Requested format is not available». Pasa
        # con el vídeo vertical: un reel de 720p mide 720x1280, y esos 1280
        # superan cualquier tope pensado para vídeo apaisado.
        respaldo = "/b" if alto else ""
        if not opts.prefer_mp4:
            return f"{general}{respaldo}"
        # H.264 primero: es el unico codec que decodifica por hardware
        # cualquier movil. Un MP4 con AV1 o VP9 se reproduce a tirones o no se
        # reproduce. Si no lo hay, se baja a cualquier MP4 y luego a lo general.
        return (f"bv*[vcodec^=avc1]{alto}+ba[ext=m4a]/"
                f"bv*[ext=mp4]{alto}+ba[ext=m4a]/"
                f"b[ext=mp4]{alto}/{general}{respaldo}")

    @staticmethod
    def _argumentos_postproceso(opts: DownloadOptions) -> dict[str, list[str]]:
        """Argumentos extra para FFmpeg, dirigidos a un postprocesador concreto.

        La clave `extractaudio+ffmpeg` apunta solo a la conversión de audio.
        Con la clave `default` el filtro llegaría también a los pasos que
        copian el flujo (metadatos, carátula), y ffmpeg aborta al mezclar un
        filtro con «-c copy». Comprobado contra el resolutor de yt-dlp.
        """
        argumentos: dict[str, list[str]] = {}
        if opts.normalize:
            argumentos["extractaudio+ffmpeg"] = ["-af", f"loudnorm={NIVEL_SONORIDAD}"]
        if opts.audio_only:
            # Lo comparten los dos convertidores de miniatura. El paso a PNG
            # ignora el submuestreo y elige el suyo; el paso a JPEG lo usa.
            argumentos["thumbnailsconvertor+ffmpeg"] = [
                "-vf", FILTRO_PORTADA,
                "-q:v", CALIDAD_JPEG_PORTADA,
                "-pix_fmt", SUBMUESTREO_PORTADA,
            ]
        return argumentos

    @staticmethod
    def _postprocesadores(opts: DownloadOptions, caratula: bool = True) -> list[dict]:
        pps: list[dict] = []
        if opts.clean_tags:
            # En `pre_process`, así que el archivo también sale con el
            # nombre limpio y no solo la etiqueta de dentro.
            pps.append({"key": "MetadataParser", "actions": acciones_etiquetas(),
                        "when": "pre_process"})
        if opts.audio_only:
            pps.append({
                "key": "FFmpegExtractAudio",
                "preferredcodec": opts.audio_format,
                "preferredquality": opts.audio_bitrate,
            })
        if opts.audio_only and caratula:
            # Convierte la miniatura antes de incrustarla, que es cuando se le
            # puede aplicar el recorte: al incrustarla ya va con «-c copy».
            # Dos pasos, a PNG y luego a JPEG, a propósito: si el destino
            # coincide con el origen, yt-dlp se salta la conversión y no habría
            # recorte. Así el que de verdad convierte recorta y limita, y
            # siempre sale un JPEG cuadrado de LADO_PORTADA como mucho: un PNG
            # de 1400 pesaría de seis a nueve veces más dentro de cada canción.
            pps.append({"key": "FFmpegThumbnailsConvertor", "format": "png"})
            pps.append({"key": "FFmpegThumbnailsConvertor", "format": "jpg"})
        if opts.skip_sponsors:
            pps.append({"key": "SponsorBlock", "categories": list(SPONSOR_CATEGORIES),
                        "when": "after_filter"})
            pps.append({"key": "ModifyChapters", "remove_sponsor_segments": list(SPONSOR_CATEGORIES)})
        pps.append({"key": "FFmpegMetadata", "add_metadata": True, "add_chapters": True})
        if opts.subtitles and not opts.audio_only:
            pps.append({"key": "FFmpegEmbedSubtitle", "already_have_subtitle": False})
        if caratula:
            pps.append({"key": "EmbedThumbnail", "already_have_thumbnail": False})
        if opts.split_chapters and opts.audio_only:
            # Al final, para que cada pista herede la carátula ya incrustada.
            pps.append({"key": "FFmpegSplitChapters", "force_keyframes": False})
        return pps

    def _notificar(self, datos: dict) -> None:
        if self._on_progress is None:
            return
        nombre = datos.get("filename") or ""
        self._on_progress(DownloadProgress(
            status=datos.get("status") or "",
            filename=Path(nombre).name if nombre else "",
            downloaded=datos.get("downloaded_bytes") or 0,
            total=datos.get("total_bytes") or datos.get("total_bytes_estimate"),
            speed=datos.get("speed"),
            eta=datos.get("eta"),
        ))

    @staticmethod
    def _single_video(info, *, incomplete=False):
        if info.get("_type") in {"playlist", "multi_video"}:
            return "Pasa la URL de un video individual, no de una lista o canal."
        if info.get("is_live"):
            return "El video está en directo. Usa la URL cuando la transmisión termine."
        return None


def argumentos_etiquetas(*, titulo: str, artista: str, album: str | None = None,
                         pista: int | None = None) -> list[str]:
    """Los «-metadata» de FFmpeg para escribir las etiquetas en cualquier formato.

    Cada una va dos veces: en la cabecera general, que es donde la lee el MP3,
    y en la pista de audio, que es donde la guardan Opus y OGG. Con solo la
    general, en un Opus seguía mandando el título que traía la pista.
    """
    etiquetas = {"title": titulo, "artist": artista}
    if album:
        etiquetas["album"] = album
    if pista:
        etiquetas["track"] = str(pista)
    argumentos: list[str] = []
    for clave, valor in etiquetas.items():
        argumentos += ["-metadata", f"{clave}={valor}", "-metadata:s:a:0", f"{clave}={valor}"]
    return argumentos


def escribir_etiquetas(origen: Path, destino: Path, *, titulo: str, artista: str,
                       album: str | None = None, pista: int | None = None,
                       sin_capitulos: bool = False) -> None:
    """Reescribe título y artista (y si se dan, álbum y número) de un audio ya descargado.

    Con «-c copy -map 0» el sonido y la carátula pasan tal cual: solo cambia la
    cabecera, así que no se pierde calidad ni tarda. FFmpeg no sabe escribir
    sobre el archivo que está leyendo, de ahí que el destino tenga que ser otro
    y sea quien llama el que lo ponga en su sitio. `sin_capitulos` quita los
    capítulos, que en una pista sacada de un álbum serían los del álbum entero.
    """
    if not origen.is_file():
        raise DownloadError("No se encontró el archivo que se quería etiquetar.")
    ffmpeg = _preparar_ffmpeg()
    orden = [
        ffmpeg, "-y", "-i", str(origen),
        "-map", "0", "-c", "copy",
        *(["-map_chapters", "-1"] if sin_capitulos else []),
        # La versión 3 es la que entienden todos los reproductores; con la 4
        # hay teléfonos que no leen ni el título.
        "-id3v2_version", "3",
        *argumentos_etiquetas(titulo=titulo, artista=artista, album=album, pista=pista),
        str(destino),
    ]
    try:
        resultado = subprocess.run(orden, capture_output=True, text=True, check=False)
    except OSError as exc:
        raise DownloadError(f"No se pudo ejecutar FFmpeg: {exc}") from exc
    if resultado.returncode != 0 or not destino.is_file():
        detalle = (resultado.stderr or "").strip().splitlines()
        raise DownloadError(
            "No se pudieron escribir las etiquetas: " + (detalle[-1] if detalle else "falló FFmpeg"))


#: Quién dice ser la app al pedir. MusicBrainz pide «Aplicación/versión ( contacto )».
AGENTE = "Tumbao/2.0 ( https://github.com/Ruben716/descargar-mp3-o-mp4 )"


def _json_remoto(direccion: str) -> dict:
    """Pide un JSON y devuelve {} si algo sale mal.

    Quedarse sin carátula no puede tumbar una descarga que ya salió bien, así
    que aquí ningún fallo sube: se responde vacío y el siguiente proveedor lo
    intenta.
    """
    try:
        peticion = Request(direccion, headers={"User-Agent": AGENTE})
        with urlopen(peticion, timeout=20) as respuesta:
            datos = json.loads(respuesta.read().decode("utf-8"))
    except (OSError, ValueError, http.client.HTTPException):
        return {}
    return datos if isinstance(datos, dict) else {}


def _portada_itunes(artista: str, titulo: str, lado: int) -> list[str]:
    """El catálogo de Apple. Redimensiona a la medida que se le pida."""
    datos = _json_remoto("https://itunes.apple.com/search?" + urlencode({
        "term": f"{artista} {titulo}".strip(),
        "entity": "song",
        "limit": 1,
    }))
    resultados = datos.get("results") or []
    if not resultados:
        return []
    # Devuelve una miniatura de 100, pero la misma imagen existe en grande
    # cambiándole la medida a la propia dirección.
    pequena = str(resultados[0].get("artworkUrl100") or "")
    if not pequena:
        return []
    return versiones_grandes(pequena, lado) or [pequena.replace("100x100bb", f"{lado}x{lado}bb")]


def _portada_deezer(artista: str, titulo: str, lado: int) -> list[str]:
    """Deezer. Hasta 1900 píxeles, y encuentra bastante más que Apple.

    Medido: da la cara con los remixes y las sesiones largas, que es justo
    donde el catálogo de Apple se queda en blanco. Si la grande falla, queda
    su «cover_xl» de 1000 como respaldo.
    """
    datos = _json_remoto("https://api.deezer.com/search?" + urlencode({
        "q": f"{artista} {titulo}".strip(),
        "limit": 1,
    }))
    resultados = datos.get("data") or []
    if not resultados:
        return []
    album = resultados[0].get("album") or {}
    grande = str(album.get("cover_xl") or "")
    if not grande or DEEZER_SIN_PORTADA in grande:
        # El hueco que pone Deezer cuando no hay carátula no es una portada.
        return []
    return versiones_grandes(grande, lado) or [grande]


def _portada_coverart(artista: str, titulo: str, lado: int) -> list[str]:
    """MusicBrainz y su archivo de carátulas, ambos abiertos.

    Va el último de los tres porque falla más con lo comercial, pero recoge
    ediciones y rarezas que los otros dos no tienen fichadas. Solo existen las
    medidas 250, 500 y 1200, así que no se le pide otra. La del grupo de
    ediciones sirve cuando la edición encontrada no tiene carátula propia.
    """
    if not artista.strip():
        return []
    datos = _json_remoto("https://musicbrainz.org/ws/2/release?" + urlencode({
        "query": f'artist:"{artista}" AND release:"{titulo}"',
        "fmt": "json",
        "limit": 1,
    }))
    ediciones = datos.get("releases") or []
    if not ediciones:
        return []
    identificador = str(ediciones[0].get("id") or "")
    if not identificador:
        return []
    candidatas = [f"https://coverartarchive.org/release/{identificador}/front-1200"]
    grupo = str((ediciones[0].get("release-group") or {}).get("id") or "")
    if grupo:
        candidatas.append(f"https://coverartarchive.org/release-group/{grupo}/front-1200")
    candidatas.append(f"https://coverartarchive.org/release/{identificador}/front-500")
    return candidatas


#: A quién se le pregunta por la carátula y en qué orden.
#:
#: Primero el que da la imagen más grande y, según se baja, los que encuentran
#: más cosas. Cada uno da sus candidatas de mayor a menor, y solo se pregunta
#: al siguiente si ninguna de las suyas se pudo bajar. Si no la tiene nadie, la
#: canción se queda con el fotograma del vídeo, que es como estaba antes.
PROVEEDORES_PORTADA: tuple[tuple[str, Callable[[str, str, int], list[str]]], ...] = (
    ("itunes", _portada_itunes),
    ("deezer", _portada_deezer),
    ("coverart", _portada_coverart),
)


def candidatas_portada(artista: str, titulo: str, *, lado: int = LADO_PORTADA) -> Iterator[str]:
    """Las direcciones de la carátula oficial, de la mejor a la peor.

    Es perezoso: al siguiente proveedor no se le pregunta hasta que se agotan
    las candidatas del anterior. Así, si la grande de Apple falla al bajarla,
    se prueba la de Deezer, y en lo corriente solo se consulta uno.
    """
    if not f"{artista}{titulo}".strip():
        return
    vistas: set[str] = set()
    for _nombre, buscar in PROVEEDORES_PORTADA:
        try:
            encontradas: list[str] | str | None = buscar(artista, titulo, lado)
        except Exception:
            # Un proveedor que se porte raro no puede dejar sin probar a los
            # que vienen detrás.
            continue
        if isinstance(encontradas, str):
            # Una cadena suelta se recorrería letra a letra.
            encontradas = [encontradas]
        for direccion in encontradas or []:
            if direccion and direccion not in vistas:
                vistas.add(direccion)
                yield direccion


def buscar_portada(artista: str, titulo: str, *, lado: int = LADO_PORTADA) -> str | None:
    """Dirección de la carátula oficial, o None si no la tiene nadie."""
    return next(candidatas_portada(artista, titulo, lado=lado), None)


def _cabecera_jpeg(datos: bytes) -> tuple[int, int, int] | None:
    """El marcador SOF de un JPEG con su ancho y su alto.

    El marcador dice si es de línea base (C0, C1) o progresivo (C2), que hay
    reproductores de coche que no saben leer.
    """
    if datos[:2] != b"\xff\xd8":
        return None
    i = 2
    while i + 9 < len(datos):
        if datos[i] != 0xFF:
            i += 1
            continue
        marca = datos[i + 1]
        if marca == 0xFF:
            i += 1
            continue
        if marca in (0xD8, 0x01) or 0xD0 <= marca <= 0xD7:
            i += 2
            continue
        largo = struct.unpack(">H", datos[i + 2:i + 4])[0]
        if 0xC0 <= marca <= 0xCF and marca not in (0xC4, 0xC8, 0xCC):
            alto, ancho = struct.unpack(">HH", datos[i + 5:i + 9])
            return marca, ancho, alto
        i += 2 + largo
    return None


def medidas_imagen(datos: bytes) -> tuple[int, int] | None:
    """Ancho y alto de un JPEG, un PNG o un WebP, leídos de su cabecera.

    Sin dependencias, como cabecera_sin_perdida con el FLAC. None quiere decir
    que no es una imagen: una página de error que llega con código 200, por
    ejemplo.
    """
    if datos[:8] == b"\x89PNG\r\n\x1a\n" and len(datos) >= 24:
        ancho, alto = struct.unpack(">II", datos[16:24])
        return ancho, alto
    if datos[:4] == b"RIFF" and datos[8:12] == b"WEBP":
        trozo = datos[12:16]
        if trozo == b"VP8X" and len(datos) >= 30:
            return (int.from_bytes(datos[24:27], "little") + 1,
                    int.from_bytes(datos[27:30], "little") + 1)
        if trozo == b"VP8 " and len(datos) >= 30:
            ancho, alto = struct.unpack("<HH", datos[26:30])
            return ancho & 0x3FFF, alto & 0x3FFF
        if trozo == b"VP8L" and len(datos) >= 25:
            bits = int.from_bytes(datos[21:25], "little")
            return (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1
        return None
    jpeg = _cabecera_jpeg(datos)
    return (jpeg[1], jpeg[2]) if jpeg else None


def corregir_extensiones_miniaturas(info: dict) -> list[str]:
    """Renombra cada miniatura ya bajada a la extensión de lo que es por dentro.

    hearthis, por ejemplo, sirve JPEG con nombre «.png». FFmpeg lee una imagen
    según su extensión, así que al pasarla a JPEG para incrustarla fallaba y,
    con ella, la descarga entera, con el audio ya bajado. yt-dlp ya lo corrige
    con los WebP (``fixup_webp``), pero no con el resto. Devuelve las rutas que
    cambió; lo que no se reconoce o no se puede leer se deja como estaba.
    """
    cambiadas: list[str] = []
    por_mover = info.get("__files_to_move")
    for miniatura in info.get("thumbnails") or []:
        ruta = miniatura.get("filepath") if isinstance(miniatura, dict) else None
        if not ruta:
            continue
        actual = Path(ruta)
        try:
            with actual.open("rb") as archivo:
                real = _extension_imagen(archivo.read(16))
        except OSError:
            continue
        if not real or actual.suffix.lower() in {real, ".jpeg" if real == ".jpg" else real}:
            continue
        nueva = actual.with_suffix(real)
        try:
            actual.replace(nueva)
        except OSError:
            continue
        miniatura["filepath"] = str(nueva)
        # Igual que hace yt-dlp con los WebP: al final se mueve con su nombre nuevo.
        if isinstance(por_mover, dict) and ruta in por_mover:
            por_mover[str(nueva)] = str(Path(por_mover.pop(ruta)).with_suffix(real))
        cambiadas.append(str(nueva))
    return cambiadas


def _corrector_de_miniaturas():
    """El postprocesador que aplica :func:`corregir_extensiones_miniaturas`.

    Va en «before_dl»: las miniaturas ya están escritas y aún no las ha tocado
    ningún conversor.
    """
    try:
        from yt_dlp.postprocessor.common import PostProcessor
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc

    class ExtensionRealPP(PostProcessor):
        def run(self, info):
            for ruta in corregir_extensiones_miniaturas(info):
                self.to_screen(f'Miniatura renombrada a su formato real: "{ruta}"')
            return [], info

    return ExtensionRealPP()


def _extension_imagen(datos: bytes) -> str:
    """La extensión que corresponde a la firma, o «» si no se reconoce."""
    if datos[:3] == b"\xff\xd8\xff":
        return ".jpg"
    if datos[:8] == b"\x89PNG\r\n\x1a\n":
        return ".png"
    if datos[:4] == b"RIFF" and datos[8:12] == b"WEBP":
        return ".webp"
    return ""


def necesita_ajuste(datos: bytes, lado: int = LADO_PORTADA) -> bool:
    """Si hay que recortarla o recomprimirla antes de incrustarla.

    Solo se deja tal cual un JPEG de línea base, cuadrado, de «lado» como mucho
    y que no pase de PESO_MAX_PORTADA: Apple y Deezer ya la sirven así, y
    recomprimir un JPEG siempre pierde algo.
    """
    if datos[:3] != b"\xff\xd8\xff" or len(datos) > PESO_MAX_PORTADA:
        return True
    jpeg = _cabecera_jpeg(datos)
    if not jpeg:
        return True
    marca, ancho, alto = jpeg
    return not (marca in (0xC0, 0xC1) and ancho == alto and ancho <= lado)


def preparar_portada(imagen: Path, lado: int = LADO_PORTADA) -> Path:
    """La carátula lista para incrustar: un JPEG cuadrado de «lado» como mucho.

    Si ya lo es, se devuelve tal cual. Si FFmpeg falla, también: una portada
    sin ajustar es mejor que ninguna.
    """
    try:
        datos = imagen.read_bytes()
    except OSError:
        return imagen
    if not necesita_ajuste(datos, lado):
        return imagen
    salida = imagen.with_name(f"{imagen.stem}.ajustada.jpg")
    # FFmpeg elige el decodificador por la extensión: un PNG que se llame .jpg
    # no lo sabría leer. Se le da el nombre que dice su firma.
    tipo = _extension_imagen(datos)
    entrada = imagen
    if tipo and imagen.suffix.lower() not in {tipo, ".jpeg" if tipo == ".jpg" else tipo}:
        entrada = imagen.with_name(f"{imagen.stem}.origen{tipo}")
    filtro = RECORTE_CUADRADO + f",scale='min(iw,{lado})':'min(ih,{lado})':flags=lanczos"
    try:
        if entrada != imagen:
            shutil.copyfile(imagen, entrada)
        orden = [
            _preparar_ffmpeg(), "-y", "-f", "image2", "-pattern_type", "none",
            "-i", str(entrada),
            "-vf", filtro, "-q:v", CALIDAD_JPEG_PORTADA, "-pix_fmt", SUBMUESTREO_PORTADA,
            "-frames:v", "1", "-update", "1",
            str(salida),
        ]
        resultado = subprocess.run(orden, capture_output=True, text=True, check=False)
    except (OSError, DownloadError):
        return imagen
    finally:
        if entrada != imagen:
            entrada.unlink(missing_ok=True)
    if resultado.returncode != 0 or not salida.is_file():
        salida.unlink(missing_ok=True)
        return imagen
    return salida


def descargar_portada(direcciones: Iterable[str] | str, destino: Path) -> str | None:
    """Trae a disco la primera de las candidatas que sea de verdad una imagen.

    Devuelve la dirección que funcionó, o None si no sirvió ninguna. Lo que
    pasa de TOPE_DESCARGA_PORTADA o no es una imagen (una página de error con
    código 200) se descarta y se prueba la siguiente.
    """
    if isinstance(direcciones, str):
        # Una cadena suelta se recorrería letra a letra.
        direcciones = (direcciones,)
    for direccion in direcciones:
        try:
            peticion = Request(direccion, headers={"User-Agent": AGENTE})
            with urlopen(peticion, timeout=20) as respuesta:
                datos = respuesta.read(TOPE_DESCARGA_PORTADA + 1)
        except (OSError, ValueError, http.client.HTTPException):
            continue
        if not datos or len(datos) > TOPE_DESCARGA_PORTADA or medidas_imagen(datos) is None:
            continue
        try:
            destino.write_bytes(datos)
        except OSError:
            return None
        return direccion
    return None


def bloque_portada_ogg(datos: bytes, medidas: tuple[int, int] | None = None) -> str:
    """La carátula como la guarda un Ogg: un bloque PICTURE de FLAC en base64.

    Es lo mismo que hace el EmbedThumbnail del motor con los Opus.
    """
    try:
        from mutagen.flac import Picture
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc
    imagen = Picture()
    imagen.type = 3
    imagen.mime = "image/png" if datos[:8] == b"\x89PNG\r\n\x1a\n" else "image/jpeg"
    imagen.desc = "Cover (front)"
    imagen.data = datos
    if medidas is None:
        medidas = medidas_imagen(datos)
    if medidas:
        imagen.width, imagen.height = medidas
        imagen.depth = 24
    return base64.b64encode(imagen.write()).decode("ascii")


def _incrustar_en_ogg(origen: Path, destino: Path, imagen: Path) -> None:
    """Pone la carátula en un Opus o un Ogg, donde FFmpeg no sabe hacerlo.

    FFmpeg (6.1 y 7.0) no escribe «attached_pic» en Ogg: falla siempre con
    «Invalid argument». Al asignar la clave, la carátula vieja se sustituye.
    """
    try:
        import mutagen
    except ImportError as exc:
        raise DownloadError(FALTAN_DEPENDENCIAS) from exc
    try:
        datos = imagen.read_bytes()
        shutil.copyfile(origen, destino)
        archivo = mutagen.File(destino)
        if archivo is None:
            raise DownloadError("No se pudo incrustar la carátula: formato desconocido.")
        archivo["METADATA_BLOCK_PICTURE"] = [bloque_portada_ogg(datos)]
        archivo.save()
    except (mutagen.MutagenError, OSError) as exc:
        raise DownloadError(f"No se pudo incrustar la carátula: {exc}") from exc


def incrustar_portada(origen: Path, destino: Path, imagen: Path) -> None:
    """Pega la imagen dentro del audio, sustituyendo la que tuviera.

    «-map 0:a» coge solo el sonido del original, de modo que la carátula vieja
    se queda fuera; si no, quedarían las dos y cada reproductor enseñaría la
    que le diera la gana. El audio pasa con «-c copy», sin recomprimir. En
    Opus y Ogg va con mutagen, porque ahí FFmpeg no sabe.
    """
    if not origen.is_file():
        raise DownloadError("No se encontró el archivo al que poner la carátula.")
    if not imagen.is_file():
        raise DownloadError("No se encontró la imagen de la carátula.")
    if origen.suffix.lower() in {".opus", ".ogg"}:
        _incrustar_en_ogg(origen, destino, imagen)
        return
    ffmpeg = _preparar_ffmpeg()
    orden = [
        ffmpeg, "-y", "-i", str(origen), "-i", str(imagen),
        "-map", "0:a", "-map", "1:v", "-c", "copy",
        "-id3v2_version", "3",
        "-metadata:s:v", "title=Album cover",
        "-metadata:s:v", "comment=Cover (front)",
        "-disposition:v", "attached_pic",
        str(destino),
    ]
    try:
        resultado = subprocess.run(orden, capture_output=True, text=True, check=False)
    except OSError as exc:
        raise DownloadError(f"No se pudo ejecutar FFmpeg: {exc}") from exc
    if resultado.returncode != 0 or not destino.is_file():
        detalle = (resultado.stderr or "").strip().splitlines()
        raise DownloadError(
            "No se pudo incrustar la carátula: " + (detalle[-1] if detalle else "falló FFmpeg"))


def partes_del_nombre(nombre: str) -> tuple[str, str]:
    """Artista y tema sacados del nombre de archivo.

    Con las etiquetas limpias los archivos salen como «Artista - Tema [id]», y
    eso basta para buscar la carátula. Sin guion no hay artista que sacar.
    """
    limpio = re.sub(r"\.[a-zA-Z0-9]{2,4}$", "", nombre)
    limpio = re.sub(r"\s*\[[^\]]+\]\s*$", "", limpio).strip()
    corte = re.search(rf"\s+[{GUIONES}]\s+", limpio)
    if not corte:
        return "", limpio
    return limpio[: corte.start()].strip(), limpio[corte.end() :].strip()


def nombre_con_etiquetas(nombre: str, *, titulo: str, artista: str) -> str:
    """El nombre de archivo que corresponde a esas etiquetas.

    Conserva la extensión y el identificador entre corchetes, que es con lo que
    se reconoce la pista y se evita volver a descargarla. Sin artista no se
    inventa un guion suelto.
    """
    extension = ""
    resto = nombre
    if "." in nombre:
        resto, _, sufijo = nombre.rpartition(".")
        extension = f".{sufijo}"
    identificador = ""
    marca = re.search(r"\s*(\[[^\]]+\])\s*$", resto)
    if marca:
        identificador = f" {marca.group(1)}"

    limpio = f"{artista.strip()} - {titulo.strip()}" if artista.strip() else titulo.strip()
    # Los mismos caracteres que rechaza Android en un nombre de archivo.
    limpio = re.sub(r'[\\/:*?"<>|]', " ", limpio)
    limpio = re.sub(r"\s+", " ", limpio).strip()
    if not limpio:
        return nombre
    return f"{limpio}{identificador}{extension}"


# -- utilidades del sistema ------------------------------------------------
def actualizar_motor() -> int:
    """Actualiza yt-dlp en el intérprete actual."""
    orden = [sys.executable, "-m", "pip", "install", "--upgrade", "yt-dlp[default]"]
    try:
        return subprocess.call(orden)
    except OSError as exc:
        raise DownloadError(f"No se pudo actualizar el motor: {exc}") from exc


def abrir_carpeta(ruta: Path) -> None:
    """Abre la carpeta en el explorador del sistema; nunca interrumpe la descarga."""
    try:
        if sys.platform == "win32":
            os.startfile(ruta)  # type: ignore[attr-defined]
        elif sys.platform == "darwin":
            subprocess.call(["open", str(ruta)])
        else:
            subprocess.call(["xdg-open", str(ruta)])
    except OSError:
        pass


def leer_portapapeles() -> str:
    """Devuelve el texto del portapapeles sin dependencias externas."""
    try:
        if sys.platform == "win32":
            orden = ["powershell", "-NoProfile", "-Command", "Get-Clipboard"]
        elif sys.platform == "darwin":
            orden = ["pbpaste"]
        else:
            orden = ["xclip", "-selection", "clipboard", "-o"]
        salida = subprocess.run(orden, capture_output=True, text=True, timeout=15, check=False)
        return salida.stdout.strip()
    except (OSError, subprocess.SubprocessError) as exc:
        raise DownloadError(f"No se pudo leer el portapapeles: {exc}") from exc
