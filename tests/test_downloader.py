import base64
import contextlib
import http.client
import io
import itertools
import json
import shutil
import struct
import subprocess
import tempfile
import types
import unittest
from pathlib import Path
from typing import ClassVar
from unittest.mock import Mock, patch
from urllib.parse import unquote_plus

from descargador.application import (
    CheckQuality,
    DownloadVideo,
    ImportPlaylist,
    InspectVideo,
    SearchVideos,
    StreamVideo,
)
from descargador.cli import (
    _alternar_normalizar,
    acciones_ajustes,
    construir_opciones,
    crear_parser,
    describir_ajustes,
    formato_tamano,
    formato_tiempo,
    leer_lista,
    main,
)
from descargador.domain import (
    FORMATOS_SIN_NORMALIZAR,
    FUENTES_DE_LISTAS,
    GUIONES,
    AudioQuality,
    DownloadError,
    DownloadOptions,
    DownloadProgress,
    DownloadRequest,
    DownloadResult,
    PlaybackSource,
    Playlist,
    SearchQuery,
    VideoInfo,
    parse_section,
    parse_timestamp,
)
from descargador.infrastructure import (
    CALIDAD_JPEG_PORTADA,
    DEEZER_SIN_PORTADA,
    ES_AUDIUS,
    FILTRO_PORTADA,
    INTENTOS_TRANSITORIOS,
    LADO_PORTADA,
    LICENCIA_LIBRE,
    PESO_MAX_PORTADA,
    PLANTILLA_CAPITULO,
    PREFIJOS_BUSQUEDA,
    YtDlpDownloader,
    _consultar,
    _corrector_de_miniaturas,
    _extractor_ccmixter,
    _extractor_ytmusic,
    _extraer,
    _portada_coverart,
    _portada_deezer,
    _portada_itunes,
    archivo_ccmixter,
    argumentos_etiquetas,
    bloque_portada_ogg,
    buscar_portada,
    cabecera_sin_perdida,
    calidad_audius,
    calidad_commons,
    calidad_de,
    calidad_de_archivo,
    calidad_jamendo,
    candidatas_portada,
    clave_jamendo,
    codec_legible,
    con_miniaturas_grandes,
    corregir_extensiones_miniaturas,
    datos_ytmusic,
    descargar_portada,
    enlace_de_archive,
    enlace_de_episodio,
    escribir_etiquetas,
    formatos_commons,
    formatos_jamendo,
    incrusta_caratula,
    incrustar_portada,
    info_ccmixter,
    json_ccmixter,
    medidas_imagen,
    mensaje_claro,
    necesita_ajuste,
    necesita_portada_oficial,
    nombre_con_etiquetas,
    original_sin_perdida,
    partes_del_nombre,
    partir_episodio,
    preparar_portada,
    trozos,
    versiones_grandes,
)


class DownloadTests(unittest.TestCase):
    def test_rejects_invalid_urls_before_adapter(self):
        invalidas = ("", "hola", "file:///video.mp4", "ftp://example.com/a",
                     "https://", "https://a:bad/v", "https://a/a b")
        for url in invalidas:
            with self.subTest(url=url):
                adapter = Mock()
                with self.assertRaises(DownloadError):
                    DownloadVideo(adapter).execute(url, Path("out"))
                adapter.download.assert_not_called()

    def test_normalizes_url_and_passes_destination(self):
        adapter = Mock()
        adapter.download.return_value = DownloadResult((Path("out/video.mp4"),))
        result = DownloadVideo(adapter).execute("  https://example.com/v?a=1&b=2  ", Path("out"))
        esperada = DownloadRequest("https://example.com/v?a=1&b=2", Path("out"))
        adapter.download.assert_called_once_with(esperada)
        self.assertEqual(result.files, (Path("out/video.mp4"),))

    def test_cli_invalid_url_returns_failure_without_traceback(self):
        output = io.StringIO()
        with contextlib.redirect_stderr(output):
            code = main(["incorrecta"])
        self.assertEqual(code, 1)
        self.assertIn("URL válida", output.getvalue())
        self.assertNotIn("Traceback", output.getvalue())

    def test_inspect_use_case_delegates_without_downloading(self):
        adapter = Mock()
        adapter.inspect.return_value = VideoInfo("Un video")
        info = InspectVideo(adapter).execute("https://example.com/v", Path("out"))
        self.assertEqual(info.title, "Un video")
        adapter.download.assert_not_called()


class OptionTests(unittest.TestCase):
    def test_rejects_invalid_options(self):
        casos = [{"quality": 0}, {"quality": -720}, {"audio_format": "wma"}, {"audio_bitrate": "alto"}]
        for caso in casos:
            with self.subTest(**caso), self.assertRaises(DownloadError):
                DownloadOptions(**caso)

    def test_rejects_inverted_section(self):
        with self.assertRaises(DownloadError):
            DownloadOptions(section=(120.0, 30.0))

    def test_el_tope_de_audio_tiene_que_ser_positivo(self):
        for tope in (0, -96):
            with self.subTest(tope=tope), self.assertRaises(DownloadError):
                DownloadOptions(max_audio_kbps=tope)
        self.assertEqual(DownloadOptions(max_audio_kbps=96).max_audio_kbps, 96)

    def test_parses_timestamps(self):
        self.assertEqual(parse_timestamp("90"), 90)
        self.assertEqual(parse_timestamp("1:30"), 90)
        self.assertEqual(parse_timestamp("01:02:03"), 3723)

    def test_parses_sections_with_open_ends(self):
        self.assertEqual(parse_section("00:30-02:15"), (30.0, 135.0))
        self.assertEqual(parse_section("-1:00"), (0.0, 60.0))
        self.assertEqual(parse_section("1:00-")[0], 60.0)

    def test_rejects_malformed_sections(self):
        for texto in ("", "0:30", "2:15-0:30", "a-b", "1:2:3:4-5"):
            with self.subTest(texto=texto), self.assertRaises(DownloadError):
                parse_section(texto)

    def test_progress_percent(self):
        self.assertAlmostEqual(DownloadProgress("downloading", downloaded=50, total=200).percent, 25.0)
        self.assertIsNone(DownloadProgress("downloading", downloaded=50).percent)


class AdapterTests(unittest.TestCase):
    """Comprueban la traducción a opciones de yt-dlp sin tocar la red."""

    def test_filter_rejects_playlists_and_live(self):
        self.assertIsNotNone(YtDlpDownloader._single_video({"_type": "playlist"}))
        self.assertIsNotNone(YtDlpDownloader._single_video({"is_live": True}))
        self.assertIsNone(YtDlpDownloader._single_video({"title": "normal"}))

    def test_thumbnail_is_skipped_when_ffprobe_is_missing(self):
        """Sin ffprobe la carátula se omite en video, pero nunca en audio."""
        sin_probe = [p["key"] for p in YtDlpDownloader._postprocesadores(DownloadOptions(), caratula=False)]
        self.assertNotIn("EmbedThumbnail", sin_probe)
        self.assertIn("FFmpegMetadata", sin_probe)
        with patch("descargador.infrastructure.shutil.which", return_value=None):
            self.assertTrue(incrusta_caratula(audio_only=True))
            self.assertFalse(incrusta_caratula(audio_only=False))

    def test_format_selection(self):
        self.assertEqual(YtDlpDownloader._seleccion_formato(DownloadOptions()), "bv*+ba/b")
        # Con destino sin pérdida se busca lo mejor que haya, originales incluidos.
        self.assertEqual(
            YtDlpDownloader._seleccion_formato(DownloadOptions(audio_only=True, audio_format="flac")),
            "ba/b")
        # El tope va con «?»: un formato que no diga su altura no se descarta.
        self.assertIn("height<=?720", YtDlpDownloader._seleccion_formato(DownloadOptions(quality=720)))

    def test_mp4_preference_asks_for_h264_first(self):
        """En el movil el contenedor y el codec deciden si el video se reproduce."""
        seleccion = YtDlpDownloader._seleccion_formato(DownloadOptions(prefer_mp4=True, quality=720))
        self.assertTrue(seleccion.startswith("bv*[vcodec^=avc1][height<=?720]"))
        # Debe conservar alternativas: si no hay H.264, algo se descarga igual.
        self.assertIn("/bv*[height<=?720]+ba/", seleccion)
        self.assertEqual(seleccion.count("height<=?720"), 5)

    def test_audio_extracted_before_embedding_thumbnail(self):
        claves = [p["key"] for p in YtDlpDownloader._postprocesadores(DownloadOptions(audio_only=True))]
        self.assertLess(claves.index("FFmpegExtractAudio"), claves.index("EmbedThumbnail"))
        self.assertIn("FFmpegMetadata", claves)

    def test_subtitles_only_embedded_for_video(self):
        video = [p["key"] for p in YtDlpDownloader._postprocesadores(DownloadOptions(subtitles=("es",)))]
        solo_audio = DownloadOptions(subtitles=("es",), audio_only=True)
        audio = [p["key"] for p in YtDlpDownloader._postprocesadores(solo_audio)]
        self.assertIn("FFmpegEmbedSubtitle", video)
        self.assertNotIn("FFmpegEmbedSubtitle", audio)

    def test_sponsorblock_needs_both_postprocessors(self):
        claves = [p["key"] for p in YtDlpDownloader._postprocesadores(DownloadOptions(skip_sponsors=True))]
        self.assertLess(claves.index("SponsorBlock"), claves.index("ModifyChapters"))

    def test_sin_normalizar_no_se_pasan_argumentos_a_ffmpeg(self):
        self.assertEqual(YtDlpDownloader._argumentos_postproceso(DownloadOptions()), {})

    def test_el_filtro_de_volumen_va_solo_a_la_conversion_de_audio(self):
        # Con la clave «default» el filtro llegaría también a los pasos que
        # copian el flujo (metadatos, carátula) y ffmpeg abortaría.
        opciones = DownloadOptions(audio_only=True, normalize=True)
        argumentos = YtDlpDownloader._argumentos_postproceso(opciones)

        conLoudnorm = [k for k, v in argumentos.items() if any("loudnorm" in a for a in v)]
        self.assertEqual(conLoudnorm, ["extractaudio+ffmpeg"])
        self.assertEqual(argumentos["extractaudio+ffmpeg"][0], "-af")

    def test_yt_dlp_entrega_el_filtro_donde_lo_esperamos(self):
        """Comprueba el acuerdo con yt-dlp, no nuestro diccionario.

        Si en una versión futura cambia cómo resuelve las claves, esto avisa
        antes de que el filtro se cuele en un paso que copia el flujo.
        """
        from yt_dlp.utils._utils import _configuration_args

        argumentos = YtDlpDownloader._argumentos_postproceso(
            DownloadOptions(audio_only=True, normalize=True))
        # Las mismas claves que arma yt_dlp al escribir el archivo de salida.
        salida = ["_o1", "_o", ""]

        def recibe(postprocesador):
            return _configuration_args(postprocesador, argumentos, "ffmpeg", salida)

        self.assertIn("loudnorm", " ".join(recibe("ExtractAudio")))
        self.assertEqual(recibe("Metadata"), [])
        self.assertEqual(recibe("EmbedThumbnail"), [])


class FragmentoTests(unittest.TestCase):
    """Acotar un trozo es de lo más fácil de escribir mal."""

    def test_un_punto_en_vez_de_dos_puntos_no_pasa_en_silencio(self):
        # Regresión: «0.30-2.15» se leía como 0,3 y 2,15 segundos, así que
        # recortaba un trozo de dos segundos sin avisar. Parecía que la
        # función no servía, y en realidad hacía lo que se le pedía.
        for texto in ("0.30-2.15", "1,30-2,15"):
            with self.subTest(texto=texto), self.assertRaises(DownloadError) as caso:
                parse_section(texto)
            self.assertIn("dos puntos", str(caso.exception))

    def test_el_guion_largo_del_teclado_tambien_vale(self):
        # Muchos teclados de móvil cambian solos el guion normal por uno largo.
        for guion in GUIONES:
            with self.subTest(guion=guion):
                self.assertEqual(parse_section(f"00:30{guion}02:15"), (30.0, 135.0))

    def test_las_horas_tambien_valen(self):
        # Para un concierto o un set de dos horas hacen falta. Ya funcionaba,
        # pero la pantalla decia «minutos y segundos» y nadie lo adivinaba.
        self.assertEqual(parse_timestamp("1:05:30"), 3930.0)
        self.assertEqual(parse_section("1:05:00-1:12:30"), (3900.0, 4350.0))
        # Y cruzando la hora, que es donde se nota si el cálculo está bien.
        self.assertEqual(parse_section("59:30-1:00:30"), (3570.0, 3630.0))

    def test_los_extremos_se_pueden_dejar_sueltos(self):
        self.assertEqual(parse_section("1:30-")[0], 90.0)
        self.assertEqual(parse_section("-2:00"), (0.0, 120.0))

    def test_sigue_valiendo_lo_de_siempre(self):
        self.assertEqual(parse_section("00:30-02:15"), (30.0, 135.0))
        self.assertEqual(parse_section("30-60"), (30.0, 60.0))
        self.assertEqual(parse_section("00:30 - 02:15"), (30.0, 135.0))


class MensajesTests(unittest.TestCase):
    """Lo que escupe el motor está en inglés y no dice qué hacer."""

    def test_una_pista_protegida_se_explica_y_se_ofrece_salida(self):
        # Pasa con las subidas oficiales de los sellos en SoundCloud.
        mensaje = mensaje_claro(Exception("ERROR: [soundcloud] 19166: This video is DRM protected"))
        self.assertIn("protegida", mensaje)
        self.assertIn("YouTube", mensaje)
        self.assertNotIn("DRM protected", mensaje)

    def test_los_fallos_conocidos_se_cuentan_en_castellano(self):
        casos = {
            "ERROR: [youtube] abc: Video unavailable": "disponible",
            "ERROR: [youtube] abc: Private video": "privado",
            "ERROR: Requested format is not available": "formato",
            "OSError: No space left on device": "espacio",
        }
        for crudo, esperado in casos.items():
            with self.subTest(crudo=crudo):
                self.assertIn(esperado, mensaje_claro(Exception(crudo)))

    def test_un_fallo_desconocido_se_cuenta_tal_cual(self):
        # Inventarse una explicación para algo que no se conoce sería peor:
        # el texto original al menos deja rastro para diagnosticarlo.
        mensaje = mensaje_claro(Exception("algo que nunca habiamos visto"))
        self.assertIn("algo que nunca habiamos visto", mensaje)

    def test_una_pista_protegida_no_se_reintenta(self):
        # Repetirlo tres veces no va a quitarle el candado.
        motor = YtDlpDownloader()
        fallo = Mock(side_effect=DownloadError("Esa pista está protegida por su sello"))
        with patch.object(YtDlpDownloader, "_intentar", fallo), self.assertRaises(DownloadError):
            motor.download(DownloadRequest("https://example.com/v", Path("out")))
        self.assertEqual(fallo.call_count, 1)


class PortadaOficialTests(unittest.TestCase):
    """La carátula del disco en vez del fotograma del vídeo."""

    class _RespuestaFalsa:
        def __init__(self, cuerpo):
            self._cuerpo = cuerpo

        def read(self, _tope=-1):
            return self._cuerpo

        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False

    def test_se_pide_la_grande_y_no_la_miniatura(self):
        # El catálogo devuelve una de 100 píxeles; la misma existe en 1400 sin
        # más que cambiarle la medida a la dirección.
        cuerpo = (b'{"results": [{"artworkUrl100": '
                  b'"https://is1-ssl.mzstatic.com/image/thumb/Music/v4/a/b/source/100x100bb.jpg"}]}')
        with patch("descargador.infrastructure.urlopen",
                   return_value=self._RespuestaFalsa(cuerpo)):
            direccion = buscar_portada("Un Grupo", "Un Tema")
        self.assertEqual(
            direccion,
            f"https://is1-ssl.mzstatic.com/image/thumb/Music/v4/a/b/source/{LADO_PORTADA}x{LADO_PORTADA}bb.jpg")

    @staticmethod
    def _tabla(*proveedores):
        """Sustituye la lista de proveedores; la tabla guarda las funciones ya
        resueltas, asi que parchear sus nombres sueltos no la cambiaria."""
        return patch(
            "descargador.infrastructure.PROVEEDORES_PORTADA",
            tuple((f"falso{i}", f) for i, f in enumerate(proveedores)),
        )

    def test_se_pregunta_por_orden_y_se_para_en_el_primero(self):
        # Primero el que da la imagen mas grande; a los demas ni se les pregunta.
        uno = Mock(return_value=["https://a/1"])
        dos = Mock(return_value=["https://b/2"])
        with self._tabla(uno, dos):
            self.assertEqual(buscar_portada("Un Grupo", "Un Tema"), "https://a/1")
        uno.assert_called_once_with("Un Grupo", "Un Tema", LADO_PORTADA)
        dos.assert_not_called()

    def test_si_el_primero_no_la_tiene_se_prueba_el_siguiente(self):
        # Medido con casos reales: los remixes y las sesiones largas no estan
        # en el catalogo de Apple pero si en el siguiente proveedor.
        dos = Mock(return_value="https://b/2")
        tres = Mock()
        with self._tabla(Mock(return_value=None), dos, tres):
            self.assertEqual(buscar_portada("Un Grupo", "Un Remix"), "https://b/2")
        dos.assert_called_once()
        tres.assert_not_called()

    def test_un_proveedor_caido_no_corta_la_cadena(self):
        # Si uno se cae hay que seguir preguntando, no quedarse sin portada.
        with self._tabla(Mock(side_effect=RuntimeError("uf")), Mock(return_value="https://b/2")):
            self.assertEqual(buscar_portada("Un Grupo", "Un Tema"), "https://b/2")

    def test_si_no_la_tiene_ninguno_se_queda_el_fotograma(self):
        # Devolver None es lo que deja la cancion con la imagen del video.
        with self._tabla(Mock(return_value=None), Mock(return_value=None)):
            self.assertIsNone(buscar_portada("Nadie", "Nada"))

    def test_cada_proveedor_lee_su_propia_respuesta(self):
        # Cada catalogo contesta con una forma distinta; lo que importa es que
        # de todas salga una direccion de imagen.
        casos = (
            (_portada_itunes, b'{"results": [{"artworkUrl100": "https://x/a/100x100bb.jpg"}]}'),
            (_portada_deezer, b'{"data": [{"album": {"cover_xl": "https://y/b.jpg"}}]}'),
        )
        for buscar, cuerpo in casos:
            red = patch("descargador.infrastructure.urlopen",
                        return_value=self._RespuestaFalsa(cuerpo))
            with self.subTest(proveedor=buscar.__name__), red:
                self.assertTrue(buscar("Un Grupo", "Un Tema", 1200))

    def test_sin_resultados_no_se_inventa_una_portada(self):
        with patch("descargador.infrastructure.urlopen",
                   return_value=self._RespuestaFalsa(b'{"results": []}')):
            self.assertIsNone(buscar_portada("Nadie", "Nada"))

    def test_sin_artista_ni_titulo_ni_se_pregunta(self):
        with patch("descargador.infrastructure.urlopen") as red:
            self.assertIsNone(buscar_portada("", "   "))
        red.assert_not_called()

    def test_un_fallo_de_red_deja_la_descarga_en_pie(self):
        # La canción ya se bajó bien: quedarse sin la portada buena no puede
        # convertirse en un error.
        with patch("descargador.infrastructure.urlopen", side_effect=OSError("sin red")):
            self.assertIsNone(buscar_portada("Un Grupo", "Un Tema"))

    def test_la_portada_vieja_se_queda_fuera(self):
        """Comprueba la orden de FFmpeg, no a FFmpeg."""
        with tempfile.TemporaryDirectory() as carpeta:
            audio = Path(carpeta) / "tema.mp3"
            audio.write_bytes(b"audio")
            imagen = Path(carpeta) / "arte.jpg"
            imagen.write_bytes(b"imagen")
            destino = Path(carpeta) / "sale.mp3"

            def fingir(orden, **_):
                destino.write_bytes(b"audio")
                return subprocess.CompletedProcess(orden, 0, "", "")

            with (
                patch("descargador.infrastructure._preparar_ffmpeg", return_value="ffmpeg"),
                patch("descargador.infrastructure.subprocess.run", side_effect=fingir) as corrio,
            ):
                incrustar_portada(audio, destino, imagen)

            orden = corrio.call_args.args[0]
            # Del original se coge solo el sonido: así la carátula anterior no
            # sobrevive y no quedan dos dentro del mismo archivo.
            self.assertIn("0:a", orden)
            self.assertIn("1:v", orden)
            self.assertIn("attached_pic", orden)
            self.assertEqual(orden[orden.index("-c") + 1], "copy")

    def test_sin_imagen_se_dice_claro(self):
        with tempfile.TemporaryDirectory() as carpeta:
            audio = Path(carpeta) / "tema.mp3"
            audio.write_bytes(b"audio")
            with self.assertRaises(DownloadError):
                incrustar_portada(audio, Path(carpeta) / "sale.mp3", Path("no-existe.jpg"))

    def test_el_artista_y_el_tema_salen_del_nombre_del_archivo(self):
        self.assertEqual(
            partes_del_nombre("Soda Stereo - De Musica Ligera [T_Fk].mp3"),
            ("Soda Stereo", "De Musica Ligera"))
        # Sin guion no hay artista, pero el tema sigue sirviendo para buscar.
        self.assertEqual(partes_del_nombre("Un tema suelto [x].mp3"), ("", "Un tema suelto"))
        # El guion que parte es el primero: el tema puede llevar los suyos.
        self.assertEqual(
            partes_del_nombre("Artista - Tema - con guion [id].mp3"),
            ("Artista", "Tema - con guion"))


def _jpeg(ancho: int, alto: int, marca: int = 0xC0, relleno: bytes = b"") -> bytes:
    """Un JPEG mínimo: la firma, un APP0 opcional y el SOF con las medidas."""
    app0 = b"\xff\xe0" + struct.pack(">H", len(relleno) + 2) + relleno if relleno else b""
    sof = b"\xff" + bytes([marca]) + struct.pack(">HBHHB", 17, 8, alto, ancho, 3) + bytes(9)
    return b"\xff\xd8" + app0 + sof + b"\xff\xd9"


def _png(ancho: int, alto: int) -> bytes:
    return b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + struct.pack(">II", ancho, alto) + bytes(5)


class _Respuesta:
    """Una respuesta de urlopen que respeta el tope de lectura."""

    def __init__(self, cuerpo: bytes):
        self._cuerpo = cuerpo

    def read(self, tope: int = -1) -> bytes:
        return self._cuerpo if tope < 0 else self._cuerpo[:tope]

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False


class VersionesGrandesTests(unittest.TestCase):
    """La misma carátula en grande, cambiando la medida en la dirección."""

    def test_cada_cdn_da_su_version_grande(self):
        apple = "https://is1-ssl.mzstatic.com/image/thumb/Music125/v4/aa/bb/cc/uuid/source"
        deezer = "https://cdn-images.dzcdn.net/images/cover/3da6aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        caa = "https://coverartarchive.org/release/76df3287-6cda-33eb-8e9a-044b5e15ffdd/front"
        casos = (
            (f"{apple}/100x100bb.jpg", [f"{apple}/1400x1400bb.jpg"]),
            (f"{deezer}/1000x1000-000000-80-0-0.jpg",
             [f"{deezer}/1400x1400-000000-80-0-0.jpg", f"{deezer}/1000x1000-000000-80-0-0.jpg"]),
            ("https://f4.bcbits.com/img/a1638428842_5.jpg", ["https://f4.bcbits.com/img/a1638428842_10.jpg"]),
            ("https://i1.sndcdn.com/artworks-000123-abc-large.jpg",
             ["https://i1.sndcdn.com/artworks-000123-abc-original.jpg",
              "https://i1.sndcdn.com/artworks-000123-abc-t500x500.jpg"]),
            ("https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/maxresdefault.webp",
             ["https://i.ytimg.com/vi/dQw4w9WgXcQ/oar2.jpg",
              "https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg"]),
            (f"{caa}-250", [f"{caa}-1200", f"{caa}-500"]),
            ("https://lh3.googleusercontent.com/abcDEF_123=w120-h120-l90-rj",
             ["https://lh3.googleusercontent.com/abcDEF_123=w1400-h1400-l90-rj"]),
            ("https://usercontent.jamendo.com?type=album&id=29279&width=300&trackid=196219",
             ["https://usercontent.jamendo.com?type=album&id=29279&width=600&trackid=196219"]),
            ("https://example.com/x.jpg", []),
        )
        for entrada, esperado in casos:
            with self.subTest(entrada=entrada):
                self.assertEqual(versiones_grandes(entrada, 1400), esperado)

    def test_bandcamp_nunca_pide_el_original(self):
        # El «_0» puede ser un PNG con nombre .jpg, y FFmpeg no lo sabría leer.
        self.assertEqual(versiones_grandes("https://f4.bcbits.com/img/a1_5.jpg", 2000),
                         ["https://f4.bcbits.com/img/a1_10.jpg"])

    def test_deezer_nunca_pasa_de_1900(self):
        # Con 2000 o más su CDN responde 403.
        url = "https://cdn-images.dzcdn.net/images/cover/3da6aaaaaaaaaaaaaaaaaaaaaaaaaaaa/1000x1000-000000-80-0-0.jpg"
        self.assertIn("/1900x1900-", versiones_grandes(url, lado=3000)[0])

    def test_el_hueco_de_deezer_no_es_una_portada(self):
        url = f"https://e-cdns-images.dzcdn.net/images/cover/{DEEZER_SIN_PORTADA}/1000x1000-000000-80-0-0.jpg"
        self.assertEqual(versiones_grandes(url), [])
        cuerpo = json.dumps({"data": [{"album": {"cover_xl": url}}]}).encode()
        with patch("descargador.infrastructure.urlopen", return_value=_Respuesta(cuerpo)):
            self.assertEqual(_portada_deezer("Un Grupo", "Un Tema", LADO_PORTADA), [])
        # Y la cadena sigue con el siguiente proveedor.
        siguiente = Mock(return_value=["https://b/2"])
        with (
            patch("descargador.infrastructure.urlopen", return_value=_Respuesta(cuerpo)),
            PortadaOficialTests._tabla(_portada_deezer, siguiente),
        ):
            self.assertEqual(list(candidatas_portada("Un Grupo", "Un Tema")), ["https://b/2"])


class CandidatasPortadaTests(unittest.TestCase):
    def test_coverart_solo_pide_tallas_que_existen(self):
        cuerpo = json.dumps({"releases": [{"id": "rel-1", "release-group": {"id": "grupo-1"}}]}).encode()
        with patch("descargador.infrastructure.urlopen", return_value=_Respuesta(cuerpo)):
            candidatas = _portada_coverart("A", "B", 1400)
        self.assertTrue(all(c.endswith(("-1200", "-500")) for c in candidatas), candidatas)
        self.assertIn("https://coverartarchive.org/release-group/grupo-1/front-1200", candidatas)
        self.assertEqual(candidatas[0], "https://coverartarchive.org/release/rel-1/front-1200")

    def test_las_candidatas_se_piden_perezosamente(self):
        uno = Mock(return_value=["https://a/1", "https://a/2"])
        dos = Mock(return_value=["https://b/1"])
        with PortadaOficialTests._tabla(uno, dos):
            candidatas = candidatas_portada("A", "B")
            self.assertEqual(next(candidatas), "https://a/1")
            uno.assert_called_once()
            dos.assert_not_called()
            self.assertEqual(list(candidatas), ["https://a/2", "https://b/1"])
        dos.assert_called_once()

    def test_un_proveedor_que_lanza_no_corta_la_cadena(self):
        with PortadaOficialTests._tabla(Mock(side_effect=RuntimeError("uf")), Mock(return_value=["https://b"])):
            self.assertEqual(list(candidatas_portada("A", "B")), ["https://b"])

    def test_una_cadena_suelta_no_se_recorre_letra_a_letra(self):
        with PortadaOficialTests._tabla(Mock(return_value="https://a/1"), Mock(return_value=None)):
            self.assertEqual(list(candidatas_portada("A", "B")), ["https://a/1"])

    def test_sin_nada_que_buscar_no_sale_nada(self):
        uno = Mock(return_value=["https://a/1"])
        with PortadaOficialTests._tabla(uno):
            self.assertEqual(list(candidatas_portada(" ", "")), [])
        uno.assert_not_called()


class DescargarPortadaTests(unittest.TestCase):
    def setUp(self):
        carpeta = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, carpeta, ignore_errors=True)
        self.destino = carpeta / "portada.jpg"

    def test_si_la_grande_falla_se_baja_la_siguiente(self):
        from urllib.error import HTTPError

        fallo = HTTPError("https://a/grande", 404, "No existe", http.client.HTTPMessage(), None)
        with patch("descargador.infrastructure.urlopen",
                   side_effect=[fallo, _Respuesta(_jpeg(1400, 1400))]):
            usada = descargar_portada(["https://a/grande", "https://a/menor"], self.destino)
        self.assertEqual(usada, "https://a/menor")
        self.assertTrue(self.destino.is_file())

    def test_lo_que_no_es_imagen_no_se_guarda(self):
        with patch("descargador.infrastructure.urlopen",
                   return_value=_Respuesta(b"<html>error</html>")):
            self.assertIsNone(descargar_portada(["https://a/1"], self.destino))
        self.assertFalse(self.destino.exists())

    def test_lo_que_pasa_del_tope_se_descarta(self):
        enorme = _jpeg(1400, 1400) + bytes(100)
        with (
            patch("descargador.infrastructure.TOPE_DESCARGA_PORTADA", 10),
            patch("descargador.infrastructure.urlopen", return_value=_Respuesta(enorme)),
        ):
            self.assertIsNone(descargar_portada(["https://a/1"], self.destino))
        self.assertFalse(self.destino.exists())

    def test_una_direccion_suelta_tambien_vale(self):
        with patch("descargador.infrastructure.urlopen",
                   return_value=_Respuesta(_jpeg(500, 500))) as red:
            self.assertEqual(descargar_portada("https://a/1", self.destino), "https://a/1")
        red.assert_called_once()


class MedidasImagenTests(unittest.TestCase):
    def test_lee_las_medidas_de_la_cabecera(self):
        webp = (b"RIFF" + bytes(4) + b"WEBP" + b"VP8X" + bytes(8)
                + (1399).to_bytes(3, "little") + (799).to_bytes(3, "little"))
        casos = (
            (_png(3000, 3000), (3000, 3000)),
            (_jpeg(1280, 720, marca=0xC2, relleno=b"JFIF\x00" + bytes(9)), (1280, 720)),
            (webp, (1400, 800)),
            (b"basura", None),
            (b"", None),
        )
        for datos, esperado in casos:
            with self.subTest(esperado=esperado):
                self.assertEqual(medidas_imagen(datos), esperado)

    def test_necesita_ajuste(self):
        self.assertFalse(necesita_ajuste(_jpeg(1400, 1400) + bytes(300_000)))
        self.assertTrue(necesita_ajuste(_png(1400, 1400)))
        self.assertTrue(necesita_ajuste(_jpeg(3000, 3000)))
        self.assertTrue(necesita_ajuste(_jpeg(1280, 720)))
        self.assertTrue(necesita_ajuste(_jpeg(1400, 1400) + bytes(PESO_MAX_PORTADA)))
        # Hay reproductores de coche que no leen el JPEG progresivo.
        self.assertTrue(necesita_ajuste(_jpeg(1400, 1400, marca=0xC2)))


class PrepararPortadaTests(unittest.TestCase):
    def setUp(self):
        self.carpeta = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.carpeta, ignore_errors=True)

    def test_no_toca_lo_que_ya_esta_bien(self):
        imagen = self.carpeta / "a.jpg"
        imagen.write_bytes(_jpeg(1400, 1400))
        with patch("descargador.infrastructure.subprocess.run") as corrio:
            self.assertEqual(preparar_portada(imagen), imagen)
        corrio.assert_not_called()

    def test_ajusta_y_recomprime(self):
        # Un PNG con nombre .jpg: FFmpeg elige el decodificador por la extensión.
        imagen = self.carpeta / "a.portada.jpg"
        imagen.write_bytes(_png(3000, 3000))

        def fingir(orden, **_):
            Path(orden[-1]).write_bytes(_jpeg(1400, 1400))
            return subprocess.CompletedProcess(orden, 0, "", "")

        with (
            patch("descargador.infrastructure._preparar_ffmpeg", return_value="ffmpeg"),
            patch("descargador.infrastructure.subprocess.run", side_effect=fingir) as corrio,
        ):
            lista = preparar_portada(imagen)
        orden = corrio.call_args.args[0]
        self.assertEqual(orden[orden.index("-vf") + 1], FILTRO_PORTADA)
        self.assertEqual(orden[orden.index("-q:v") + 1], CALIDAD_JPEG_PORTADA)
        self.assertEqual(orden[orden.index("-pattern_type") + 1], "none")
        self.assertTrue(orden[orden.index("-i") + 1].endswith(".png"))
        self.assertEqual(lista.suffix, ".jpg")
        self.assertNotEqual(lista, imagen)
        self.assertTrue(lista.is_file())
        # La copia con el nombre bueno no se queda suelta.
        self.assertEqual(sorted(p.name for p in self.carpeta.iterdir()),
                         ["a.portada.ajustada.jpg", "a.portada.jpg"])

    def test_si_ffmpeg_falla_se_usa_la_original(self):
        imagen = self.carpeta / "a.png"
        imagen.write_bytes(_png(3000, 3000))
        with (
            patch("descargador.infrastructure._preparar_ffmpeg", return_value="ffmpeg"),
            patch("descargador.infrastructure.subprocess.run",
                  return_value=subprocess.CompletedProcess([], 1, "", "mal")),
        ):
            self.assertEqual(preparar_portada(imagen), imagen)


class IncrustarPortadaTests(unittest.TestCase):
    def test_en_opus_va_por_mutagen_y_no_por_ffmpeg(self):
        from mutagen.flac import Picture

        class Falso(dict):
            guardado = False

            def save(self):
                self.guardado = True

        falso = Falso()
        datos = _jpeg(1400, 1400)
        with tempfile.TemporaryDirectory() as carpeta:
            audio = Path(carpeta) / "tema.opus"
            audio.write_bytes(b"OggS")
            imagen = Path(carpeta) / "arte.jpg"
            imagen.write_bytes(datos)
            sale = Path(carpeta) / "sale.opus"
            with (
                patch("mutagen.File", return_value=falso),
                patch("descargador.infrastructure.subprocess.run") as corrio,
            ):
                incrustar_portada(audio, sale, imagen)
            corrio.assert_not_called()
            self.assertTrue(sale.is_file())
        self.assertTrue(falso.guardado)
        imagen_dentro = Picture(base64.b64decode(falso["METADATA_BLOCK_PICTURE"][0]))
        self.assertEqual(imagen_dentro.type, 3)
        self.assertEqual(imagen_dentro.mime, "image/jpeg")
        self.assertEqual(imagen_dentro.data, datos)

    def test_bloque_portada_ogg_es_un_picture_valido(self):
        from mutagen.flac import Picture

        imagen = Picture(base64.b64decode(bloque_portada_ogg(_png(600, 600))))
        self.assertEqual((imagen.mime, imagen.width, imagen.height), ("image/png", 600, 600))

    def test_si_mutagen_falla_se_dice_claro(self):
        from mutagen import MutagenError

        with tempfile.TemporaryDirectory() as carpeta:
            audio = Path(carpeta) / "tema.ogg"
            audio.write_bytes(b"OggS")
            imagen = Path(carpeta) / "arte.jpg"
            imagen.write_bytes(_jpeg(10, 10))
            with (
                patch("mutagen.File", side_effect=MutagenError("roto")),
                self.assertRaises(DownloadError),
            ):
                incrustar_portada(audio, Path(carpeta) / "sale.ogg", imagen)


class MiniaturasGrandesTests(unittest.TestCase):
    """El motor prueba primero la carátula grande y, si no existe, la de siempre."""

    BASE: ClassVar[dict] = {
        "id": "1", "title": "t", "extractor": "prueba", "extractor_key": "Prueba",
        "webpage_url": "https://x",
        "formats": [{"format_id": "mp3", "url": "https://x/a.mp3", "ext": "mp3",
                     "vcodec": "none", "acodec": "mp3"}],
    }

    def _procesar(self, info: dict) -> dict:
        from yt_dlp import YoutubeDL

        with YoutubeDL({"quiet": True}) as motor:
            return motor.process_ie_result(con_miniaturas_grandes(info), download=False)

    def test_el_motor_elige_la_grande(self):
        bandcamp = {**self.BASE, "thumbnail": "https://f4.bcbits.com/img/a1638428842_5.jpg"}
        self.assertTrue(self._procesar(bandcamp)["thumbnails"][-1]["url"].endswith("_10.jpg"))

        vi = "https://i.ytimg.com/vi/dQw4w9WgXcQ"
        youtube = {**self.BASE, "thumbnails": [
            {"url": "https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/maxresdefault.webp", "preference": 0},
            {"url": f"{vi}/hqdefault.jpg", "preference": -1},
            {"url": f"{vi}/sddefault.jpg", "preference": -7},
        ]}
        self.assertEqual(self._procesar(youtube)["thumbnails"][-1]["url"], f"{vi}/oar2.jpg")

    def test_las_nuevas_son_jpeg_y_heredan_extension_y_cabeceras(self):
        jamendo = {"thumbnails": [{
            "url": "https://usercontent.jamendo.com?type=album&id=1&width=300&trackid=2",
            "ext": "jpg", "http_headers": {"Referer": "https://jamendo"},
        }]}
        nueva = con_miniaturas_grandes(jamendo)["thumbnails"][-1]
        self.assertIn("width=600", nueva["url"])
        self.assertEqual(nueva["ext"], "jpg")
        self.assertEqual(nueva["http_headers"], {"Referer": "https://jamendo"})
        youtube = {"thumbnails": [{"url": "https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/maxresdefault.webp",
                                   "ext": "webp"}]}
        nuevas = con_miniaturas_grandes(youtube)["thumbnails"][1:]
        self.assertEqual({n["ext"] for n in nuevas}, {"jpg"})

    def test_sin_miniaturas_o_desconocidas_no_cambia(self):
        for info in ({}, {"thumbnail": "https://example.com/a.jpg"}):
            with self.subTest(info=info):
                self.assertIs(con_miniaturas_grandes(info), info)
        # SoundCloud ya da su original con la extensión comprobada.
        soundcloud = {"thumbnail": "https://i1.sndcdn.com/artworks-1-large.jpg"}
        self.assertIs(con_miniaturas_grandes(soundcloud), soundcloud)

    def test_las_direcciones_repetidas_no_se_duplican(self):
        vi = "https://i.ytimg.com/vi/dQw4w9WgXcQ"
        info = {"thumbnails": [{"url": f"{vi}/maxresdefault.jpg"}, {"url": f"{vi}/hqdefault.jpg"}]}
        urls = [m["url"] for m in con_miniaturas_grandes(info)["thumbnails"]]
        self.assertEqual(len(urls), len(set(urls)))
        self.assertEqual(urls.count(f"{vi}/oar2.jpg"), 1)


class PuenteCalidadTests(unittest.TestCase):
    """El tope de datos y la calidad de la musica propia, en el puente del móvil."""

    puente: ClassVar[types.ModuleType]

    @classmethod
    def setUpClass(cls):
        import importlib.util

        ruta = Path("movil/android/app/src/main/python/puente.py")
        spec = importlib.util.spec_from_file_location("puente_calidad", ruta)
        assert spec and spec.loader
        cls.puente = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.puente)

    def _opciones_de(self, **pedido) -> DownloadOptions:
        """Las opciones con las que descargar() llama al caso de uso."""
        pedidas: list[DownloadOptions] = []

        class Falso:
            def __init__(self, _motor):
                pass

            def execute(self, _url, _destino, opciones):
                pedidas.append(opciones)
                return types.SimpleNamespace(files=(), quality=None)

        with patch.object(self.puente, "DownloadVideo", Falso), patch.object(self.puente, "YtDlpDownloader"):
            crudo = self.puente.descargar("https://example.com/v", "/tmp/x", **{
                "solo_audio": True, "calidad": 0, "formato_audio": "best", **pedido})
        self.assertTrue(json.loads(crudo)["ok"], crudo)
        return pedidas[0]

    def test_el_tope_llega_a_las_opciones_de_la_descarga_de_audio(self):
        self.assertEqual(self._opciones_de(tope_kbps=96).max_audio_kbps, 96)
        self.assertIsNone(self._opciones_de(tope_kbps=0).max_audio_kbps, "0 es sin tope")
        self.assertIsNone(self._opciones_de().max_audio_kbps, "sin pedirlo no hay tope")

    def test_en_video_el_tope_no_cuenta(self):
        self.assertIsNone(self._opciones_de(solo_audio=False, calidad=720, tope_kbps=96).max_audio_kbps)

    def test_leer_calidad_de_un_flac_propio(self):
        carpeta = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, carpeta, ignore_errors=True)
        archivo = carpeta / "Mi disco - Tema.flac"
        archivo.write_bytes(CabeceraTests._flac(96000, 24))
        datos = json.loads(self.puente.leer_calidad(str(archivo)))
        self.assertEqual(datos["calidad"], {"codec": "flac", "kbps": None, "hz": 96000, "bits": 24,
                                            "sinPerdida": True})

    def test_leer_calidad_nunca_lanza_y_lo_que_no_se_sabe_queda_vacio(self):
        with patch.object(self.puente, "calidad_de_archivo", side_effect=OSError("disco roto")):
            datos = json.loads(self.puente.leer_calidad("/no/importa"))
        self.assertFalse(datos["ok"])
        self.assertIn("OSError", datos["error"])
        with patch.object(self.puente, "calidad_de_archivo", return_value=None):
            self.assertEqual(json.loads(self.puente.leer_calidad("/x.mp3")), {"ok": True, "calidad": None})


class PuentePortadasTests(unittest.TestCase):
    """La portada oficial en el puente del móvil: nunca tumba nada."""

    puente: ClassVar[types.ModuleType]

    @classmethod
    def setUpClass(cls):
        import importlib.util

        ruta = Path("movil/android/app/src/main/python/puente.py")
        spec = importlib.util.spec_from_file_location("puente_portadas", ruta)
        assert spec and spec.loader
        cls.puente = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.puente)

    def setUp(self):
        self.carpeta = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.carpeta, ignore_errors=True)
        self.archivo = self.carpeta / "Grupo - Tema [abc].opus"
        self.archivo.write_bytes(b"audio")

    def _sueltos(self) -> list[str]:
        return sorted(p.name for p in self.carpeta.iterdir() if p != self.archivo)

    def test_sin_portada_el_archivo_se_queda_igual(self):
        with patch.object(self.puente, "descargar_portada", return_value=None):
            self.assertEqual(self.puente._ponerPortadaOficial(self.archivo), self.archivo)
        self.assertEqual(self.archivo.read_bytes(), b"audio")
        self.assertEqual(self._sueltos(), [])

    def test_si_no_se_puede_incrustar_se_queda_el_original_y_se_limpia(self):
        def bajar(_candidatas, destino):
            destino.write_bytes(_jpeg(1400, 1400))
            return "https://a/1"

        with (
            patch.object(self.puente, "descargar_portada", side_effect=bajar),
            patch.object(self.puente, "incrustar_portada", side_effect=DownloadError("no")),
        ):
            self.assertEqual(self.puente._ponerPortadaOficial(self.archivo), self.archivo)
        self.assertEqual(self.archivo.read_bytes(), b"audio")
        self.assertEqual(self._sueltos(), [])

    def test_caratula_grande_la_deja_en_su_sitio(self):
        destino = self.carpeta / "portadas" / "clave.jpg"

        def bajar(_candidatas, ruta):
            ruta.write_bytes(_jpeg(1400, 1400))
            return "https://a/1"

        with patch.object(self.puente, "descargar_portada", side_effect=bajar):
            respuesta = json.loads(self.puente.caratula_grande("Grupo", "Tema", str(destino)))
        self.assertEqual(respuesta, {"ok": True, "ruta": str(destino)})
        self.assertEqual(destino.read_bytes(), _jpeg(1400, 1400))
        self.assertEqual(sorted(p.name for p in destino.parent.iterdir()), ["clave.jpg"])

    def test_caratula_grande_nunca_lanza(self):
        destino = str(self.carpeta / "clave.jpg")
        with patch.object(self.puente, "descargar_portada", return_value=None):
            self.assertFalse(json.loads(self.puente.caratula_grande("A", "B", destino))["ok"])
        with patch.object(self.puente, "descargar_portada", side_effect=RuntimeError("uf")):
            respuesta = json.loads(self.puente.caratula_grande("A", "B", destino))
        self.assertFalse(respuesta["ok"])
        self.assertIn("uf", respuesta["error"])


class FuentesTests(unittest.TestCase):
    """De dónde se busca. El adaptador no toca la red en estas pruebas."""

    def test_por_defecto_se_busca_en_youtube(self):
        self.assertEqual(SearchQuery("algo").source, "youtube")

    def test_se_rechaza_una_fuente_que_no_existe(self):
        for fuente in ("tidal", "spotify", "", "YouTube"):
            with self.subTest(fuente=fuente), self.assertRaises(DownloadError):
                SearchQuery("algo", source=fuente)

    def test_cada_fuente_usa_el_prefijo_que_le_toca(self):
        # Sin esto, buscar en SoundCloud acabaría preguntándole a YouTube.
        self.assertEqual(PREFIJOS_BUSQUEDA["youtube"], "ytsearch")
        self.assertEqual(PREFIJOS_BUSQUEDA["soundcloud"], "scsearch")
        # El Archive no tiene buscador en el motor y va por su propia API.
        self.assertNotIn("archive", PREFIJOS_BUSQUEDA)

    def test_el_caso_de_uso_traslada_la_fuente_sin_interpretarla(self):
        adaptador = Mock()
        adaptador.search.return_value = ()
        SearchVideos(adaptador).execute("algo", 5, "soundcloud")
        adaptador.search.assert_called_once_with(SearchQuery("algo", 5, "soundcloud"))

    def test_solo_el_archive_y_los_podcasts_devuelven_grabaciones_enteras(self):
        # Quien lo use tiene que tratar cada resultado como una lista: un
        # concierto entero, o un programa con sus episodios.
        self.assertEqual(FUENTES_DE_LISTAS, ("archive", "podcasts"))

    def test_la_direccion_de_soundcloud_es_la_de_la_pista_y_no_la_de_su_api(self):
        # Regresión: SoundCloud pone en «url» una dirección de su API que no
        # sirve para volver a la pista; la buena viene en «webpage_url».
        info = YtDlpDownloader._resultado({
            "id": "214693515",
            "title": "Una pista",
            "url": "https://api.soundcloud.com/tracks/soundcloud%3Atracks%3A214693515",
            "webpage_url": "https://soundcloud.com/grupo/una-pista",
        })
        self.assertEqual(info.url, "https://soundcloud.com/grupo/una-pista")

    def test_youtube_sigue_usando_su_direccion_de_siempre(self):
        # Ahí «webpage_url» llega vacío, así que no puede ganarle a «url».
        info = YtDlpDownloader._resultado({
            "id": "abc123",
            "title": "Un video",
            "url": "https://www.youtube.com/watch?v=abc123",
            "webpage_url": None,
        })
        self.assertEqual(info.url, "https://www.youtube.com/watch?v=abc123")

    def test_la_consulta_al_archive_se_ciñe_al_titulo_y_al_interprete(self):
        """Comprueba la consulta, no la red: se intercepta la llamada."""
        pedido = {}

        class RespuestaFalsa:
            def read(self):
                return b'{"response": {"docs": []}}'

            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

        def espiar(peticion, timeout=None):
            pedido["url"] = peticion.full_url
            return RespuestaFalsa()

        with patch("descargador.infrastructure.urlopen", side_effect=espiar):
            YtDlpDownloader._buscar_en_archive(SearchQuery("grateful dead", source="archive"))

        # A campo abierto salían conciertos de otros grupos.
        self.assertIn("title%3A", pedido["url"])
        self.assertIn("creator%3A", pedido["url"])
        self.assertIn("format%3AFLAC", pedido["url"])
        # Conciertos, netlabels y discos de 78: las tres colecciones a la vez.
        for coleccion in ("etree", "netlabels", "georgeblood"):
            self.assertIn(coleccion, pedido["url"])

    def test_lo_que_lucene_usa_como_operador_no_cambia_la_consulta(self):
        pedido = {}

        class RespuestaFalsa:
            def read(self):
                return b'{"response": {"docs": []}}'

            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

        def espiar(peticion, timeout=None):
            pedido["url"] = peticion.full_url
            return RespuestaFalsa()

        with patch("descargador.infrastructure.urlopen", side_effect=espiar):
            YtDlpDownloader._buscar_en_archive(
                SearchQuery('AC/DC "live" -1977', source="archive"))

        # Ni comillas, ni barras, ni signos que Lucene entienda como ordenes.
        self.assertNotIn("%22", pedido["url"])
        self.assertNotIn("%2F", pedido["url"])


class RedAndroidTests(unittest.TestCase):
    """El manejador que saca las peticiones por la red del sistema.

    Vive en el puente del móvil, no en el núcleo: es lo único del proyecto que
    depende de Android. Se carga por su ruta y no por sys.path para no colar
    sin querer la copia del núcleo que Gradle sincroniza al lado.
    """

    modulo: ClassVar = None

    @classmethod
    def setUpClass(cls):
        import importlib.util

        ruta = Path("movil/android/app/src/main/python/red_android.py")
        spec = importlib.util.spec_from_file_location("red_android_prueba", ruta)
        assert spec and spec.loader
        cls.modulo = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.modulo)

    def tearDown(self):
        self.modulo.desactivar()

    def _peticion(self, url="https://ejemplo.com/v"):
        from yt_dlp.networking import Request

        return Request(url)

    def _manejador(self):
        # yt-dlp le pasa su propio registro al construirlo; aquí basta uno mudo.
        return self.modulo.RedAndroidRH(logger=Mock())

    def test_apagado_se_aparta_para_que_siga_el_de_siempre(self):
        from yt_dlp.networking.exceptions import UnsupportedRequest

        manejador = self._manejador()
        with self.assertRaises(UnsupportedRequest):
            manejador.validate(self._peticion())

    def test_encendido_devuelve_lo_que_dio_la_red_del_sistema(self):
        recibido = {}

        def backend(url, metodo, cabeceras, datos):
            recibido.update(url=url, metodo=metodo)
            return 200, url, {"Content-Type": "text/html"}, b"<html>hola</html>"

        self.modulo.activar(backend)
        respuesta = self._manejador().send(self._peticion())

        self.assertEqual(recibido["url"], "https://ejemplo.com/v")
        self.assertEqual(recibido["metodo"], "GET")
        self.assertEqual(respuesta.status, 200)
        self.assertEqual(respuesta.read(), b"<html>hola</html>")

    def test_un_error_del_servidor_se_cuenta_como_error(self):
        from yt_dlp.networking.exceptions import HTTPError

        def backend(url, metodo, cabeceras, datos):
            return 404, url, {}, b"no esta"

        self.modulo.activar(backend)
        with self.assertRaises(HTTPError) as caso:
            self._manejador().send(self._peticion())
        self.assertEqual(caso.exception.status, 404)

    def test_si_la_red_del_sistema_falla_se_traduce_a_error_de_transporte(self):
        from yt_dlp.networking.exceptions import TransportError

        def backend(url, metodo, cabeceras, datos):
            raise OSError("sin red")

        self.modulo.activar(backend)
        with self.assertRaises(TransportError):
            self._manejador().send(self._peticion())

    def test_encender_y_apagar_deja_el_estado_donde_estaba(self):
        self.assertFalse(self.modulo.activo())
        self.modulo.activar(lambda *_: (200, "", {}, b""))
        self.assertTrue(self.modulo.activo())
        self.modulo.desactivar()
        self.assertFalse(self.modulo.activo())


class EditarEtiquetasTests(unittest.TestCase):
    def test_el_nombre_recoge_artista_y_titulo_sin_perder_el_identificador(self):
        # El identificador entre corchetes es con lo que se reconoce la pista
        # para no volver a descargarla: renombrar no puede llevárselo.
        self.assertEqual(
            nombre_con_etiquetas(
                "Soda Stereo - De Musica Ligera (Official) [T_Fk].mp3",
                titulo="De Música Ligera", artista="Soda Stereo"),
            "Soda Stereo - De Música Ligera [T_Fk].mp3")

    def test_sin_artista_no_queda_un_guion_suelto(self):
        self.assertEqual(
            nombre_con_etiquetas("Video by alguien [Dc9a].mp4", titulo="Un título", artista=""),
            "Un título [Dc9a].mp4")

    def test_los_caracteres_que_android_no_admite_se_cambian(self):
        self.assertEqual(
            nombre_con_etiquetas("Algo [id].mp3", titulo="Con / barras : raras", artista="AC/DC"),
            "AC DC - Con barras raras [id].mp3")

    def test_unas_etiquetas_vacias_dejan_el_nombre_como_estaba(self):
        self.assertEqual(
            nombre_con_etiquetas("Lo que sea [id].mp3", titulo="   ", artista="  "),
            "Lo que sea [id].mp3")

    def test_se_reescribe_la_cabecera_sin_tocar_el_sonido(self):
        """Comprueba la orden que se le da a FFmpeg, no a FFmpeg."""
        with tempfile.TemporaryDirectory() as carpeta:
            origen = Path(carpeta) / "entra.mp3"
            origen.write_bytes(b"audio")
            destino = Path(carpeta) / "sale.mp3"

            def fingir(orden, **_):
                destino.write_bytes(b"audio")
                return subprocess.CompletedProcess(orden, 0, "", "")

            with (
                patch("descargador.infrastructure._preparar_ffmpeg", return_value="ffmpeg"),
                patch("descargador.infrastructure.subprocess.run", side_effect=fingir) as corrio,
            ):
                escribir_etiquetas(origen, destino, titulo="Tema", artista="Artista")

            orden = corrio.call_args.args[0]
            # «-c copy» es lo que evita recomprimir, y «-map 0» conserva la
            # carátula, que en un MP3 viaja como un flujo de vídeo.
            self.assertIn("-c", orden)
            self.assertEqual(orden[orden.index("-c") + 1], "copy")
            self.assertIn("-map", orden)
            self.assertIn("title=Tema", orden)
            self.assertIn("artist=Artista", orden)

    def test_si_ffmpeg_falla_se_avisa_y_no_se_deja_a_medias(self):
        with tempfile.TemporaryDirectory() as carpeta:
            origen = Path(carpeta) / "entra.mp3"
            origen.write_bytes(b"audio")
            fallo = subprocess.CompletedProcess([], 1, "", "Invalid data found")

            with (
                patch("descargador.infrastructure._preparar_ffmpeg", return_value="ffmpeg"),
                patch("descargador.infrastructure.subprocess.run", return_value=fallo),
                self.assertRaises(DownloadError) as caso,
            ):
                escribir_etiquetas(origen, Path(carpeta) / "sale.mp3",
                                   titulo="T", artista="A")

            self.assertIn("Invalid data found", str(caso.exception))

    def test_un_archivo_que_no_esta_se_dice_claro(self):
        with self.assertRaises(DownloadError):
            escribir_etiquetas(Path("no-existe.mp3"), Path("sale.mp3"), titulo="T", artista="A")


class FormatoVerticalTests(unittest.TestCase):
    """El selector tiene que servir también para vídeo vertical y sin metadatos.

    Se le pregunta al selector de yt-dlp, no a nuestra cadena de texto: lo que
    importa es qué formato acaba eligiendo. No toca la red; los formatos son
    los que devuelve un reel, copiados a mano.
    """

    #: Ni un solo H.264, el vídeo separado en VP9 y más alto que ancho, y MP4
    #: sueltos que no dicen ni su resolución ni su códec.
    FORMATOS: ClassVar[list[dict]] = [
        {"format_id": "dash-a", "ext": "m4a", "vcodec": "none",
         "acodec": "mp4a.40.5", "abr": 72},
        {"format_id": "1", "ext": "mp4", "url": "https://x/1"},
        {"format_id": "3", "ext": "mp4", "url": "https://x/3"},
        {"format_id": "dash-v720", "ext": "mp4", "vcodec": "vp09.00.31.08",
         "acodec": "none", "width": 720, "height": 1280, "vbr": 1489},
        {"format_id": "dash-v1080", "ext": "mp4", "vcodec": "vp09.00.40.08",
         "acodec": "none", "width": 1080, "height": 1920, "vbr": 2677},
    ]

    @classmethod
    def _elegidos(cls, selector: str) -> list[str]:
        from yt_dlp import YoutubeDL

        with YoutubeDL({"quiet": True, "no_warnings": True, "simulate": True}) as motor:
            elegir = motor.build_format_selector(selector)
            return [
                f["format_id"]
                for f in elegir({"formats": cls.FORMATOS, "incomplete_formats": False})
            ]

    def test_un_video_vertical_sin_metadatos_si_se_puede_descargar(self):
        # Regresión: con el tope estricto no quedaba ninguna rama viable y
        # yt-dlp abortaba con «Requested format is not available».
        opciones = DownloadOptions(quality=1080, prefer_mp4=True)
        self.assertTrue(self._elegidos(YtDlpDownloader._seleccion_formato(opciones)))

    def test_el_tope_estricto_era_el_que_no_dejaba_nada(self):
        # Demuestra la causa: el mismo selector sin el «?» y sin respaldo no
        # encuentra nada entre estos formatos.
        estricto = ("bv*[vcodec^=avc1][height<=1080]+ba[ext=m4a]/"
                    "bv*[ext=mp4][height<=1080]+ba[ext=m4a]/"
                    "b[ext=mp4][height<=1080]/bv*[height<=1080]+ba/b[height<=1080]")
        self.assertEqual(self._elegidos(estricto), [])

    def test_el_tope_no_descarta_lo_que_no_dice_su_altura(self):
        selector = YtDlpDownloader._seleccion_formato(
            DownloadOptions(quality=1080, prefer_mp4=True))
        self.assertIn("height<=?1080", selector)
        self.assertNotIn("height<=1080", selector)

    def test_con_tope_siempre_queda_una_rama_sin_condiciones(self):
        for opciones in (DownloadOptions(quality=720),
                         DownloadOptions(quality=720, prefer_mp4=True)):
            with self.subTest(mp4=opciones.prefer_mp4):
                self.assertTrue(
                    YtDlpDownloader._seleccion_formato(opciones).endswith("/b"))

    def test_sin_tope_la_seleccion_no_cambia(self):
        # Sin altura que limitar no hacía falta respaldo: la cadena ya acababa
        # en «b» y no se le añade uno de más.
        self.assertEqual(YtDlpDownloader._seleccion_formato(DownloadOptions()), "bv*+ba/b")

    def test_para_un_mp3_se_prefiere_un_origen_comprimido(self):
        # Se ejecuta el selector de verdad sobre los formatos que ofrece Audius:
        # para un MP3 no hace falta bajar el WAV de 70 MB y convertirlo.
        from yt_dlp import YoutubeDL

        formatos = [
            {"format_id": "mp3-320", "url": "https://a/s", "ext": "mp3", "acodec": "mp3",
             "abr": 320, "vcodec": "none"},
            {"format_id": "original", "url": "https://a/d", "ext": "wav", "acodec": "wav",
             "vcodec": "none"},
        ]

        def elegido(formato_audio: str) -> str:
            opciones = DownloadOptions(audio_only=True, audio_format=formato_audio)
            with YoutubeDL({"quiet": True}) as motor:
                selector = motor.build_format_selector(YtDlpDownloader._seleccion_formato(opciones))
                return next(selector({"formats": formatos, "has_merged_format": False,
                                      "incomplete_formats": False}))["format_id"]

        self.assertEqual(elegido("mp3"), "mp3-320")
        self.assertEqual(elegido("flac"), "original")

    def test_si_solo_hay_sin_perdida_se_baja_igual(self):
        # El Archive solo da FLAC: pedir MP3 no puede dejarlo sin nada.
        seleccion = YtDlpDownloader._seleccion_formato(DownloadOptions(audio_only=True))
        self.assertTrue(seleccion.endswith("/ba/b"))

    def test_el_tope_de_audio_elige_lo_mejor_que_quepa_y_si_no_lo_mas_flaco(self):
        seleccion = YtDlpDownloader._seleccion_formato(DownloadOptions(audio_only=True, max_audio_kbps=96))
        self.assertEqual(
            seleccion,
            "ba[abr<=?96][acodec!~='^(flac|alac|wav|aiff|pcm)']/ba[abr<=?96]/wa/b",
        )
        # Pedir un destino sin pérdida es pedir lo mejor: el tope no pinta nada.
        self.assertEqual(
            YtDlpDownloader._seleccion_formato(
                DownloadOptions(audio_only=True, audio_format="flac", max_audio_kbps=96)),
            "ba/b",
        )
        # Y en video no aplica.
        self.assertEqual(YtDlpDownloader._seleccion_formato(DownloadOptions(max_audio_kbps=96)), "bv*+ba/b")

    def test_el_tope_se_traduce_a_un_selector_que_yt_dlp_entiende(self):
        import yt_dlp

        selector = yt_dlp.YoutubeDL({"quiet": True}).build_format_selector(
            YtDlpDownloader._seleccion_formato(DownloadOptions(audio_only=True, max_audio_kbps=96)))
        # yt-dlp da por sentado que la lista va de peor a mejor, como la de YouTube.
        formatos = [
            {"format_id": "249", "ext": "webm", "acodec": "opus", "vcodec": "none", "abr": 50.0},
            {"format_id": "250", "ext": "webm", "acodec": "opus", "vcodec": "none", "abr": 70.0},
            {"format_id": "251", "ext": "webm", "acodec": "opus", "vcodec": "none", "abr": 127.0},
        ]
        elegidos = list(selector({"formats": formatos, "incomplete_formats": False}))
        self.assertEqual([f["format_id"] for f in elegidos], ["250"], "lo mejor que cabe en 96")
        # Si nada cabe, lo mas flaco.
        solo_grandes = [dict(f, abr=f["abr"] + 100) for f in formatos]
        elegidos = list(selector({"formats": solo_grandes, "incomplete_formats": False}))
        self.assertEqual([f["format_id"] for f in elegidos], ["249"])

    def test_la_portada_oficial_solo_se_busca_para_youtube(self):
        self.assertTrue(necesita_portada_oficial("https://www.youtube.com/watch?v=abc"))
        self.assertTrue(necesita_portada_oficial("https://music.youtube.com/watch?v=abc"))
        self.assertTrue(necesita_portada_oficial("https://youtu.be/abc"))
        # En las demas la imagen ya es la del disco.
        for url in ("https://audius.co/a/b", "https://x.bandcamp.com/track/b",
                    "https://soundcloud.com/a/b", "https://archive.org/details/x"):
            self.assertFalse(necesita_portada_oficial(url), url)

    def test_un_archivo_grande_se_parte_en_trozos_que_lo_cubren_entero(self):
        partes = trozos(10 * 1024 * 1024, tamano=4 * 1024 * 1024)
        self.assertEqual(len(partes), 3)
        self.assertEqual(partes[0]["start"], 0)
        # Sin huecos ni solapes: cada uno empieza donde acaba el anterior.
        for anterior, siguiente in itertools.pairwise(partes):
            self.assertEqual(anterior["end"], siguiente["start"])
        self.assertEqual(partes[-1]["end"], 10 * 1024 * 1024)


class EtiquetasTests(unittest.TestCase):
    """Cómo queda el título al limpiarlo.

    Se ejecutan las acciones de verdad contra el postprocesador de yt-dlp, no
    solo el diccionario: lo que importa es el resultado sobre un título real.
    """

    @staticmethod
    def _limpiar(titulo: str) -> dict:
        from yt_dlp import YoutubeDL
        from yt_dlp.postprocessor.metadataparser import MetadataParserPP

        from descargador.infrastructure import acciones_etiquetas

        info = {"title": titulo}
        with YoutubeDL({"quiet": True, "no_warnings": True}) as motor:
            MetadataParserPP(motor, acciones_etiquetas()).run(info)
        return info

    def test_separa_artista_y_tema_quitando_las_coletillas(self):
        casos = {
            "Bad Bunny - Titi Me Pregunto (Video Oficial)": ("Bad Bunny", "Titi Me Pregunto"),
            "Soda Stereo - De Musica Ligera (Official Video) [4K]": (
                "Soda Stereo", "De Musica Ligera"),
            "Grupo 5 - Motor y Motivo (Video Lyric Oficial)": ("Grupo 5", "Motor y Motivo"),
            "Shakira - Hips Dont Lie [Official Music Video] (HD)": ("Shakira", "Hips Dont Lie"),
        }
        for titulo, (artista, tema) in casos.items():
            with self.subTest(titulo=titulo):
                info = self._limpiar(titulo)
                self.assertEqual(info.get("artist"), artista)
                self.assertEqual(info.get("track"), tema)

    def test_la_coletilla_se_quita_sin_importar_las_mayusculas(self):
        # El patrón lleva «(?i)» dentro porque yt-dlp lo compila sin banderas;
        # sin eso, «(Video Oficial)» no casaba con la alternativa en minúsculas.
        for variante in ("(VIDEO OFICIAL)", "(Video Oficial)", "(video oficial)"):
            with self.subTest(variante=variante):
                info = self._limpiar(f"Artista - Tema {variante}")
                self.assertEqual(info.get("track"), "Tema")

    def test_una_palabra_suelta_no_se_confunde_con_una_coletilla(self):
        # Solo se mira dentro de paréntesis o corchetes: «Live» en mitad de un
        # título es parte del nombre, no una etiqueta del videoclip.
        info = self._limpiar("Coldplay - Live in Buenos Aires")
        self.assertEqual(info.get("track"), "Live in Buenos Aires")

    def test_un_titulo_sin_guion_se_deja_como_esta(self):
        info = self._limpiar("Un tema sin artista")
        self.assertIsNone(info.get("artist"))
        self.assertEqual(info["title"], "Un tema sin artista")

    def test_sin_la_opcion_no_se_toca_el_titulo(self):
        claves = [p["key"] for p in YtDlpDownloader._postprocesadores(DownloadOptions())]
        self.assertNotIn("MetadataParser", claves)

    def test_limpiar_corre_antes_de_descargar_para_que_el_archivo_salga_igual(self):
        pps = YtDlpDownloader._postprocesadores(DownloadOptions(clean_tags=True))
        parser = next(p for p in pps if p["key"] == "MetadataParser")
        self.assertEqual(parser["when"], "pre_process")

    def test_el_menu_ofrece_limpiar_las_etiquetas(self):
        for audio in (True, False):
            with self.subTest(audio=audio):
                nombres = [nombre for nombre, _ in acciones_ajustes(audio=audio)]
                self.assertIn("Etiquetas", nombres)


class CaratulaCuadradaTests(unittest.TestCase):
    def test_en_audio_se_recorta_la_miniatura_antes_de_incrustarla(self):
        # La de YouTube es 16:9 y como carátula de disco queda fatal.
        claves = [p["key"] for p in YtDlpDownloader._postprocesadores(
            DownloadOptions(audio_only=True), caratula=True)]
        self.assertLess(claves.index("FFmpegThumbnailsConvertor"), claves.index("EmbedThumbnail"))

        argumentos = YtDlpDownloader._argumentos_postproceso(DownloadOptions(audio_only=True))
        self.assertIn("crop", argumentos["thumbnailsconvertor+ffmpeg"][1])

    def test_en_audio_sale_jpeg_cuadrado_y_limitado(self):
        # Primero a PNG y luego a JPEG: si el destino coincidiera con el
        # origen, el motor se saltaría la conversión y no habría recorte.
        pps = YtDlpDownloader._postprocesadores(DownloadOptions(audio_only=True), caratula=True)
        claves = [p["key"] for p in pps]
        convertidores = [p for p in pps if p["key"] == "FFmpegThumbnailsConvertor"]
        self.assertEqual([p["format"] for p in convertidores], ["png", "jpg"])
        ultimo = len(claves) - 1 - claves[::-1].index("FFmpegThumbnailsConvertor")
        self.assertLess(ultimo, claves.index("EmbedThumbnail"))

        argumentos = YtDlpDownloader._argumentos_postproceso(DownloadOptions(audio_only=True))
        texto = " ".join(argumentos["thumbnailsconvertor+ffmpeg"])
        for trozo in ("crop", "scale", str(LADO_PORTADA), "-q:v", "yuvj420p"):
            self.assertIn(trozo, texto)

    def test_en_video_la_miniatura_se_deja_como_viene(self):
        claves = [p["key"] for p in YtDlpDownloader._postprocesadores(
            DownloadOptions(), caratula=True)]
        self.assertNotIn("FFmpegThumbnailsConvertor", claves)
        self.assertNotIn("thumbnailsconvertor+ffmpeg",
                         YtDlpDownloader._argumentos_postproceso(DownloadOptions()))

    def test_sin_caratula_no_se_convierte_nada(self):
        claves = [p["key"] for p in YtDlpDownloader._postprocesadores(
            DownloadOptions(audio_only=True), caratula=False)]
        self.assertNotIn("FFmpegThumbnailsConvertor", claves)


class NormalizarTests(unittest.TestCase):
    def test_normalizar_exige_audio(self):
        with self.assertRaises(DownloadError):
            DownloadOptions(normalize=True)

    def test_normalizar_rechaza_los_formatos_que_podrian_copiarse(self):
        for formato in FORMATOS_SIN_NORMALIZAR:
            with self.subTest(formato=formato), self.assertRaises(DownloadError):
                DownloadOptions(audio_only=True, normalize=True, audio_format=formato)

    def test_normalizar_acepta_los_que_siempre_reconvierten(self):
        for formato in ("mp3", "flac", "wav", "vorbis", "alac"):
            with self.subTest(formato=formato):
                opciones = DownloadOptions(audio_only=True, normalize=True, audio_format=formato)
                self.assertTrue(opciones.normalize)

    def test_el_tope_de_audio_esta_en_la_bandera_el_menu_y_el_resumen(self):
        args = crear_parser().parse_args(["https://example.com/v", "-a", "--tope-kbps", "96"])
        self.assertEqual(construir_opciones(args).max_audio_kbps, 96)
        self.assertIsNone(construir_opciones(crear_parser().parse_args(["https://example.com/v"])).max_audio_kbps)
        self.assertIn("Tope", [nombre for nombre, _ in acciones_ajustes(audio=True)])
        self.assertNotIn("Tope", [nombre for nombre, _ in acciones_ajustes(audio=False)])
        con_tope = DownloadOptions(audio_only=True, max_audio_kbps=96)
        resumen = " ".join(describir_ajustes(con_tope, Path("d"), audio=True))
        self.assertIn("hasta 96 kb/s", resumen)

        accion = dict(acciones_ajustes(audio=True))["Tope"]
        base = DownloadOptions(audio_only=True)
        for escrito, esperado in (("96", 96), ("0", None), ("", None), ("mucho", None)):
            with self.subTest(escrito=escrito), patch("builtins.input", return_value=escrito), \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(accion(base, Path("d"))[0].max_audio_kbps, esperado)
        with patch("builtins.input", return_value="0"):
            self.assertIsNone(accion(con_tope, Path("d"))[0].max_audio_kbps)

    def test_el_menu_de_audio_ofrece_igualar_el_volumen(self):
        # Si no está en el menú, la opción solo existiría para quien use
        # la línea de comandos.
        nombres = [nombre for nombre, _ in acciones_ajustes(audio=True)]
        self.assertIn("Volumen", nombres)

    def test_el_menu_no_deja_activarlo_con_un_formato_que_no_lo_admite(self):
        opciones = DownloadOptions(audio_only=True, audio_format="opus")
        with contextlib.redirect_stdout(io.StringIO()) as salida:
            resultado, _ = _alternar_normalizar(opciones, Path("."))
        self.assertFalse(resultado.normalize)
        self.assertIn("opus", salida.getvalue())

    def test_el_menu_lo_activa_y_lo_desactiva(self):
        opciones = DownloadOptions(audio_only=True, audio_format="mp3")
        activado, _ = _alternar_normalizar(opciones, Path("."))
        self.assertTrue(activado.normalize)
        apagado, _ = _alternar_normalizar(activado, Path("."))
        self.assertFalse(apagado.normalize)


class SearchTests(unittest.TestCase):
    def test_rejects_empty_or_oversized_searches(self):
        for caso in ({"text": ""}, {"text": "   "}, {"text": "algo", "limit": 0},
                     {"text": "algo", "limit": 26}):
            with self.subTest(**caso), self.assertRaises(DownloadError):
                SearchQuery(**caso)

    def test_trims_the_text(self):
        self.assertEqual(SearchQuery("  algo que buscar  ").text, "algo que buscar")

    def test_use_case_delegates_and_does_not_download(self):
        adaptador = Mock()
        adaptador.search.return_value = (VideoInfo("Uno", url="https://y/1"),)
        resultados = SearchVideos(adaptador).execute("algo", 5)
        adaptador.search.assert_called_once_with(SearchQuery("algo", 5))
        adaptador.download.assert_not_called()
        self.assertEqual(resultados[0].url, "https://y/1")

    def test_result_always_carries_a_usable_url(self):
        """Sin URL directa se compone desde el id, o no se podria descargar."""
        conteniendo = YtDlpDownloader._resultado({"id": "abc123", "title": "Uno"})
        self.assertEqual(conteniendo.url, "https://www.youtube.com/watch?v=abc123")
        directa = YtDlpDownloader._resultado({"id": "x", "url": "https://y/ver"})
        self.assertEqual(directa.url, "https://y/ver")


class PlaylistTests(unittest.TestCase):
    """Traer listas de otras apps sin tener que anadirlas a mano."""

    def test_rejects_an_empty_link_before_the_adapter(self):
        adaptador = Mock()
        for enlace in ("", "   "):
            with self.subTest(enlace=enlace), self.assertRaises(DownloadError):
                ImportPlaylist(adaptador).execute(enlace)
        adaptador.playlist.assert_not_called()

    def test_delegates_the_trimmed_link(self):
        adaptador = Mock()
        adaptador.playlist.return_value = Playlist(
            "Mis temas", (VideoInfo("Una", url="https://y/1"),))
        lista = ImportPlaylist(adaptador).execute("  https://y/lista  ")
        adaptador.playlist.assert_called_once_with("https://y/lista")
        self.assertEqual(lista.title, "Mis temas")
        self.assertEqual(len(lista.items), 1)
        adaptador.download.assert_not_called()

    def test_a_playlist_without_name_is_still_usable(self):
        """Sin nombre no se podria recrear la lista en la app."""
        self.assertEqual(Playlist("Mis temas").items, ())


class StreamTests(unittest.TestCase):
    """Escuchar antes de descargar, para comprobar que es lo que se busca."""

    #: Un video actual de YouTube: pistas sueltas y un manifiesto HLS que las une.
    FORMATOS: ClassVar[dict] = {
        "formats": [
            {"format_id": "233", "url": "https://cdn/a.m3u8", "vcodec": "none",
             "acodec": None, "protocol": "m3u8_native", "manifest_url": "https://cdn/maestro.m3u8"},
            {"format_id": "140", "url": "https://cdn/audio", "vcodec": "none",
             "acodec": "mp4a", "protocol": "https", "abr": 128},
            {"format_id": "251", "url": "https://cdn/mejor", "vcodec": "none",
             "acodec": "opus", "protocol": "https", "abr": 160},
            {"format_id": "137", "url": "https://cdn/video", "vcodec": "avc1",
             "acodec": "none", "protocol": "https"},
        ],
    }

    def test_video_prefers_the_hls_manifest(self):
        """YouTube ya casi nunca da imagen y sonido juntos; el manifiesto si."""
        pista = YtDlpDownloader._elegir_pista(self.FORMATOS, audio_only=False)
        self.assertEqual(pista["url"], "https://cdn/maestro.m3u8")

    def test_audio_takes_the_best_bitrate_over_http(self):
        pista = YtDlpDownloader._elegir_pista(self.FORMATOS, audio_only=True)
        self.assertEqual(pista["url"], "https://cdn/mejor")

    def test_un_formato_sin_protocolo_declarado_tambien_se_escucha(self):
        # Así llegan, sin procesar, los de los extractores propios: el de
        # Audius, por ejemplo, solo dice su dirección y su códec.
        audius = {"formats": [{"format_id": "mp3-320", "url": "https://api/stream",
                               "acodec": "mp3", "vcodec": "none", "abr": 320}]}
        pista = YtDlpDownloader._elegir_pista(audius, audio_only=True)
        self.assertEqual(pista["url"], "https://api/stream")
        # Lo que no es http sigue fuera aunque no lo diga.
        raro = {"formats": [{"url": "rtmp://cdn/a", "acodec": "aac", "vcodec": "none"}]}
        with self.assertRaises(DownloadError):
            YtDlpDownloader._elegir_pista(raro, audio_only=True)

    def test_video_falls_back_to_a_combined_format(self):
        combinado = {"formats": [
            {"url": "https://cdn/360", "vcodec": "avc1", "acodec": "mp4a", "height": 360},
            {"url": "https://cdn/720", "vcodec": "avc1", "acodec": "mp4a", "height": 720},
        ]}
        pista = YtDlpDownloader._elegir_pista(combinado, audio_only=False)
        self.assertEqual(pista["url"], "https://cdn/720")

    def test_without_anything_playable_it_says_so(self):
        with self.assertRaises(DownloadError):
            YtDlpDownloader._elegir_pista({"formats": []}, audio_only=False)

    def test_use_case_asks_for_audio_by_default(self):
        adaptador = Mock()
        adaptador.stream.return_value = PlaybackSource("https://cdn/pista", title="Una")
        pista = StreamVideo(adaptador).execute("https://example.com/v")
        self.assertTrue(adaptador.stream.call_args.args[0].options.audio_only)
        self.assertEqual(pista.title, "Una")
        adaptador.download.assert_not_called()

    def test_use_case_validates_the_url_before_the_adapter(self):
        adaptador = Mock()
        with self.assertRaises(DownloadError):
            StreamVideo(adaptador).execute("no-es-una-url")
        adaptador.stream.assert_not_called()

    def test_headers_travel_as_pairs_so_the_source_is_comparable(self):
        una = PlaybackSource("https://cdn/p", (("User-Agent", "x"),))
        otra = PlaybackSource("https://cdn/p", (("User-Agent", "x"),))
        self.assertEqual(una, otra)


class RetryTests(unittest.TestCase):
    """yt-dlp no reintenta un 403, y YouTube los devuelve de forma esporadica."""

    def _peticion(self):
        return DownloadRequest("https://example.com/v", Path("out"))

    def test_retries_a_transient_failure_and_succeeds(self):
        motor = YtDlpDownloader()
        esperado = DownloadResult((Path("v.mp4"),))
        intentos = [DownloadError("HTTP Error 403: Forbidden"), esperado]

        def fingir(_peticion):
            siguiente = intentos.pop(0)
            if isinstance(siguiente, Exception):
                raise siguiente
            return siguiente

        with patch.object(YtDlpDownloader, "_intentar", side_effect=fingir):
            self.assertEqual(motor.download(self._peticion()), esperado)
        self.assertEqual(intentos, [])

    def test_reintenta_la_pantalla_anti_robots(self):
        """TikTok sirve un desafio en vez de la pagina y yt-dlp se planta.

        Comprobado: el mismo video baja bien desde otra red, asi que la
        respuesta depende del momento y repetir tiene sentido.
        """
        motor = YtDlpDownloader()
        esperado = DownloadResult((Path("v.mp4"),))
        intentos = [
            DownloadError("ERROR: [TikTok] 768: Unexpected response from webpage request"),
            esperado,
        ]

        def fingir(_peticion):
            siguiente = intentos.pop(0)
            if isinstance(siguiente, Exception):
                raise siguiente
            return siguiente

        with patch.object(YtDlpDownloader, "_intentar", side_effect=fingir):
            self.assertEqual(motor.download(self._peticion()), esperado)
        self.assertEqual(intentos, [])

    def test_no_se_reintenta_para_siempre(self):
        # Si la web insiste en el desafio, se acaba avisando en vez de dar
        # vueltas: tres intentos y fuera.
        motor = YtDlpDownloader()
        fallo = Mock(side_effect=DownloadError("Unexpected response from webpage request"))
        with patch.object(YtDlpDownloader, "_intentar", fallo), self.assertRaises(DownloadError):
            motor.download(self._peticion())
        self.assertEqual(fallo.call_count, INTENTOS_TRANSITORIOS)

    def test_does_not_retry_a_real_error(self):
        motor = YtDlpDownloader()
        fallo = Mock(side_effect=DownloadError("Pasa la URL de un video individual."))
        with patch.object(YtDlpDownloader, "_intentar", fallo), self.assertRaises(DownloadError):
            motor.download(self._peticion())
        self.assertEqual(fallo.call_count, 1)

    def test_gives_up_after_the_last_attempt(self):
        motor = YtDlpDownloader()
        fallo = Mock(side_effect=DownloadError("HTTP Error 429: Too Many Requests"))
        with patch.object(YtDlpDownloader, "_intentar", fallo), self.assertRaises(DownloadError):
            motor.download(self._peticion())
        self.assertEqual(fallo.call_count, 3)


class CliTests(unittest.TestCase):
    def _adaptador(self, patched):
        adaptador = patched.return_value
        adaptador.download.return_value = DownloadResult((Path("descargas/v.mp4"),))
        adaptador.inspect.return_value = VideoInfo("Un video", "Autor", 90.0)
        return adaptador

    def test_quality_and_audio_flags_reach_the_adapter(self):
        with patch("descargador.cli.YtDlpDownloader") as patched:
            adaptador = self._adaptador(patched)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(main(["https://example.com/v", "-c", "720", "--subs", "es"]), 0)
        opciones = adaptador.download.call_args.args[0].options
        self.assertEqual(opciones.quality, 720)
        self.assertEqual(opciones.subtitles, ("es",))
        self.assertFalse(opciones.audio_only)

    def test_already_archived_is_skipped_not_failed(self):
        salida = io.StringIO()
        with patch("descargador.cli.YtDlpDownloader") as patched:
            adaptador = self._adaptador(patched)
            adaptador.download.return_value = DownloadResult(())
            with contextlib.redirect_stdout(salida):
                codigo = main(["https://example.com/v", "--registro"])
        self.assertEqual(codigo, 0)
        self.assertIn("Omitido", salida.getvalue())

    def test_info_inspects_without_downloading(self):
        salida = io.StringIO()
        with patch("descargador.cli.YtDlpDownloader") as patched:
            adaptador = self._adaptador(patched)
            with contextlib.redirect_stdout(salida):
                self.assertEqual(main(["https://example.com/v", "--info"]), 0)
        adaptador.download.assert_not_called()
        adaptador.inspect.assert_called_once()
        self.assertIn("Un video", salida.getvalue())

    def test_batch_continues_after_a_failure_and_reports(self):
        with tempfile.TemporaryDirectory() as carpeta:
            lista = Path(carpeta) / "urls.txt"
            lista.write_text("# comentario\nhttps://example.com/a\n\nincorrecta\n"
                             "https://example.com/b\n", encoding="utf-8")
            salida, errores = io.StringIO(), io.StringIO()
            with patch("descargador.cli.YtDlpDownloader") as patched:
                adaptador = self._adaptador(patched)
                with contextlib.redirect_stdout(salida), contextlib.redirect_stderr(errores):
                    codigo = main(["--desde", str(lista)])
        self.assertEqual(codigo, 1)
        self.assertEqual(adaptador.download.call_count, 2)
        self.assertIn("2 correctas, 1 con error", salida.getvalue())

    def test_clipboard_supplies_the_url(self):
        with patch("descargador.cli.YtDlpDownloader") as patched, \
             patch("descargador.cli.leer_portapapeles", return_value="https://example.com/v") as pegar:
            adaptador = self._adaptador(patched)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(main(["--pegar"]), 0)
        pegar.assert_called_once()
        self.assertEqual(adaptador.download.call_args.args[0].url, "https://example.com/v")

    def test_update_exits_without_touching_the_adapter(self):
        with patch("descargador.cli.actualizar_motor", return_value=0) as actualizar, \
             patch("descargador.cli.YtDlpDownloader") as patched:
            self.assertEqual(main(["--actualizar"]), 0)
        actualizar.assert_called_once()
        patched.assert_not_called()

    def test_reads_url_list_skipping_comments(self):
        with tempfile.TemporaryDirectory() as carpeta:
            lista = Path(carpeta) / "urls.txt"
            lista.write_text("# nota\n\nhttps://a.com/1\n  https://a.com/2  \n", encoding="utf-8")
            self.assertEqual(leer_lista(lista), ["https://a.com/1", "https://a.com/2"])
            vacia = Path(carpeta) / "vacia.txt"
            vacia.write_text("# solo comentarios\n", encoding="utf-8")
            with self.assertRaises(DownloadError):
                leer_lista(vacia)

    def test_interactive_menu_applies_video_settings(self):
        """1 video, 1 calidad 720, 2 subtítulos es, Enter para continuar."""
        respuestas = ["1", "1", "720", "2", "es", "", "https://example.com/v"]
        with patch("descargador.cli.YtDlpDownloader") as patched, \
             patch("builtins.input", side_effect=respuestas):
            adaptador = self._adaptador(patched)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(main([]), 0)
        opciones = adaptador.download.call_args.args[0].options
        self.assertEqual(opciones.quality, 720)
        self.assertEqual(opciones.subtitles, ("es",))

    def test_interactive_menu_applies_audio_settings(self):
        """2 audio, 1 códec m4a, 2 bitrate 320, Enter para continuar."""
        respuestas = ["2", "1", "m4a", "2", "320", "", "https://example.com/v"]
        with patch("descargador.cli.YtDlpDownloader") as patched, \
             patch("builtins.input", side_effect=respuestas):
            adaptador = self._adaptador(patched)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(main([]), 0)
        opciones = adaptador.download.call_args.args[0].options
        self.assertTrue(opciones.audio_only)
        self.assertEqual(opciones.audio_format, "m4a")
        self.assertEqual(opciones.audio_bitrate, "320")

    def test_settings_menu_keeps_value_when_input_is_invalid(self):
        respuestas = ["1", "1", "altísima", "", "https://example.com/v"]
        with patch("descargador.cli.YtDlpDownloader") as patched, \
             patch("builtins.input", side_effect=respuestas):
            adaptador = self._adaptador(patched)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(main([]), 0)
        self.assertIsNone(adaptador.download.call_args.args[0].options.quality)

    def test_settings_menu_can_cancel(self):
        with patch("descargador.cli.YtDlpDownloader") as patched, \
             patch("builtins.input", side_effect=["1", "0"]):
            adaptador = self._adaptador(patched)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(main([]), 0)
        adaptador.download.assert_not_called()

    def test_flags_skip_the_interactive_menu(self):
        with patch("descargador.cli.YtDlpDownloader") as patched, \
             patch("builtins.input", side_effect=AssertionError("no debe preguntar")):
            adaptador = self._adaptador(patched)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(main(["https://example.com/v", "-c", "480"]), 0)
        self.assertEqual(adaptador.download.call_args.args[0].options.quality, 480)

    def test_settings_menu_offers_the_right_options(self):
        video = [nombre for nombre, _ in acciones_ajustes(audio=False)]
        audio = [nombre for nombre, _ in acciones_ajustes(audio=True)]
        self.assertIn("Subtítulos", video)
        self.assertNotIn("Subtítulos", audio)
        self.assertIn("Formato", audio)
        self.assertIn("Capítulos", audio)
        self.assertNotIn("Capítulos", video)
        resumen = " ".join(describir_ajustes(DownloadOptions(quality=720), Path("descargas"), audio=False))
        self.assertIn("hasta 720p", resumen)

    def test_human_readable_helpers(self):
        self.assertEqual(formato_tamano(None), "--")
        self.assertEqual(formato_tamano(1536), "1.5 KB")
        self.assertEqual(formato_tiempo(90), "01:30")
        self.assertEqual(formato_tiempo(3723), "1:02:03")



class CalidadTests(unittest.TestCase):
    """Lo que se enseña y se compara es la calidad del origen, no del archivo."""

    def test_el_codec_se_dice_como_lo_diria_una_persona(self):
        self.assertEqual(codec_legible("mp4a.40.2"), "aac")
        self.assertEqual(codec_legible("opus"), "opus")
        self.assertEqual(codec_legible("pcm_s16le"), "pcm")
        # El original de SoundCloud llega sin códec: se deduce de la extensión.
        self.assertEqual(codec_legible(None, "wav"), "wav")
        self.assertEqual(codec_legible("none", "flac"), "flac")

    def test_audio_suelto(self):
        # Lo que devuelve YouTube al pedir solo el audio: medido, Opus a 127.
        c = calidad_de({"acodec": "opus", "abr": 126.995, "asr": 48000, "ext": "webm"})
        self.assertEqual(c, AudioQuality("opus", 127.0, 48000))
        self.assertFalse(c.lossless)

    def test_audio_que_viene_junto_al_video(self):
        info = {"requested_formats": [
            {"acodec": "none", "vcodec": "avc1", "tbr": 2500},
            {"acodec": "mp4a.40.2", "abr": 129.5, "asr": 44100},
        ]}
        self.assertEqual(calidad_de(info), AudioQuality("aac", 129.5, 44100),
                         msg="el bitrate del vídeo no cuenta")

    def test_el_original_sin_codec_declarado_es_sin_perdida(self):
        c = calidad_de({"acodec": None, "ext": "flac", "format_id": "download"})
        self.assertTrue(c.lossless)

    def test_sin_audio_no_se_inventa_una_calidad(self):
        with self.assertRaises(DownloadError):
            calidad_de({"acodec": "none", "vcodec": "avc1", "ext": "mp4"})

    def test_ordenar_pone_primero_lo_sin_perdida_y_luego_el_bitrate(self):
        youtube = AudioQuality("opus", 127.0)
        soundcloud = AudioQuality("aac", 160.0)
        archive = AudioQuality("flac", 900.0)
        sin_dato = AudioQuality("flac")
        orden = sorted([youtube, sin_dato, soundcloud, archive], key=lambda c: c.rank, reverse=True)
        self.assertEqual(orden, [archive, sin_dato, soundcloud, youtube])

    def test_se_consulta_como_musica_y_sin_tocar_la_red(self):
        adaptador = Mock()
        adaptador.quality.return_value = AudioQuality("opus", 127.0)
        CheckQuality(adaptador).execute("https://youtu.be/abc")
        peticion = adaptador.quality.call_args.args[0]
        self.assertTrue(peticion.options.audio_only)

    def test_un_enlace_invalido_no_llega_al_adaptador(self):
        adaptador = Mock()
        with self.assertRaises(DownloadError):
            CheckQuality(adaptador).execute("esto no es un enlace")
        adaptador.quality.assert_not_called()

    def test_el_drm_se_explica(self):
        texto = mensaje_claro(RuntimeError("[soundcloud] 1916636273: This video is DRM protected"))
        self.assertIn("protegida", texto)



class _Json:
    """Una respuesta HTTP de mentira con el JSON que se le pase."""

    def __init__(self, datos):
        self._datos = json.dumps(datos).encode()

    def read(self):
        return self._datos

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False


class AudiusTests(unittest.TestCase):
    """Audius: 320 kb/s siempre, y el original cuando el artista lo deja."""

    #: Lo que devolvió de verdad su API para el remix de Jay Eskar.
    CON_ORIGINAL: ClassVar[dict] = {
        "id": "0KxVOEV", "title": "Skrillex, ISOxo - Fuze (Jay Eskar Remix)",
        "user": {"name": "Jay Eskar"}, "duration": 258,
        "permalink": "/jayeskar/skrillex-isoxo-fuze-jay-eskar-remix-8",
        "is_streamable": True, "is_stream_gated": False,
        "is_downloadable": True, "is_original_available": True, "is_download_gated": False,
        "orig_filename": "Fuze (Jay Eskar Remix) SoundCloud Version.wav",
        "artwork": {"480x480": "https://img/480.jpg", "1000x1000": "https://img/1000.jpg"},
    }

    def test_el_original_en_wav_es_sin_perdida(self):
        self.assertEqual(original_sin_perdida(self.CON_ORIGINAL), "wav")
        self.assertEqual(calidad_audius(self.CON_ORIGINAL), AudioQuality("wav"))

    def test_sin_original_queda_el_streaming_a_320(self):
        pista = self.CON_ORIGINAL | {"is_original_available": False}
        self.assertEqual(calidad_audius(pista), AudioQuality("mp3", 320.0))

    def test_un_original_en_mp3_no_aporta_nada(self):
        pista = self.CON_ORIGINAL | {"orig_filename": "tema.mp3"}
        self.assertIsNone(original_sin_perdida(pista))

    def test_la_descarga_de_pago_no_cuenta_como_original(self):
        pista = self.CON_ORIGINAL | {"is_download_gated": True}
        self.assertIsNone(original_sin_perdida(pista))

    def test_lo_que_no_se_puede_escuchar_gratis_se_descarta(self):
        self.assertIsNone(calidad_audius(self.CON_ORIGINAL | {"is_stream_gated": True}))
        self.assertIsNone(calidad_audius(self.CON_ORIGINAL | {"is_streamable": False}))

    def test_la_busqueda_trae_la_calidad_ya_sabida(self):
        cerrada = self.CON_ORIGINAL | {"id": "x", "is_stream_gated": True}
        respuesta = _Json({"data": [self.CON_ORIGINAL, cerrada]})
        with patch("descargador.infrastructure.urlopen", return_value=respuesta):
            resultados = YtDlpDownloader._buscar_en_audius(SearchQuery("fuze", source="audius"))
        self.assertEqual(len(resultados), 1, msg="la cerrada no se ofrece")
        r = resultados[0]
        self.assertEqual(r.url, "https://audius.co/jayeskar/skrillex-isoxo-fuze-jay-eskar-remix-8")
        self.assertEqual(r.uploader, "Jay Eskar")
        self.assertEqual(r.quality, AudioQuality("wav"))

    def test_sus_enlaces_van_por_el_extractor_que_baja_el_original(self):
        motor = Mock()
        _extraer(motor, "https://audius.co/jayeskar/fuze-8", download=False)
        motor.add_info_extractor.assert_called_once()
        self.assertEqual(motor.extract_info.call_args.kwargs["ie_key"], "AudiusOriginal")

    def test_los_demas_enlaces_siguen_como_siempre(self):
        motor = Mock()
        _extraer(motor, "https://www.youtube.com/watch?v=abc", download=False)
        motor.add_info_extractor.assert_not_called()
        self.assertNotIn("ie_key", motor.extract_info.call_args.kwargs)

    def test_se_reconocen_sus_enlaces(self):
        self.assertTrue(ES_AUDIUS.match("https://audius.co/deadmau5/arcadia-2020-333834"))
        self.assertFalse(ES_AUDIUS.match("https://audius.co/deadmau5"))


class BandcampTests(unittest.TestCase):
    """Bandcamp: se busca con su buscador; la calidad hay que comprobarla."""

    def test_la_busqueda_saca_canciones_y_no_promete_calidad(self):
        respuesta = _Json({"auto": {"results": [
            {"name": "AMBIENT 7", "band_name": "Jeff Rosenstock", "img": "https://img/a.jpg",
             "item_url_path": "https://jeffrosenstock.bandcamp.com/track/ambient-7"},
            {"name": "Sin enlace", "band_name": "Nadie"},
        ]}})
        with patch("descargador.infrastructure.urlopen", return_value=respuesta) as red:
            resultados = YtDlpDownloader._buscar_en_bandcamp(SearchQuery("ambient", source="bandcamp"))
        self.assertEqual(len(resultados), 1)
        self.assertEqual(resultados[0].url, "https://jeffrosenstock.bandcamp.com/track/ambient-7")
        self.assertIsNone(resultados[0].quality, msg="regalado o de pago solo se sabe comprobando")
        # Se buscan canciones, no discos ni artistas.
        cuerpo = json.loads(red.call_args.args[0].data)
        self.assertEqual(cuerpo["search_filter"], "t")

    def test_un_fallo_de_red_se_cuenta(self):
        with (
            patch("descargador.infrastructure.urlopen", side_effect=OSError("sin red")),
            self.assertRaises(DownloadError) as fallo,
        ):
            YtDlpDownloader._buscar_en_bandcamp(SearchQuery("ambient", source="bandcamp"))
        self.assertIn("Bandcamp", str(fallo.exception))

    def test_las_nuevas_fuentes_se_aceptan(self):
        for fuente in ("audius", "bandcamp"):
            self.assertEqual(SearchQuery("algo", source=fuente).source, fuente)


class FallosHttpTests(unittest.TestCase):
    """Los fallos de http.client no heredan de OSError, y aun así se cuentan."""

    def test_una_cabecera_enorme_sale_como_error_nuestro(self):
        # Lo que hace ccMixter: repite el cuerpo en una cabecera de 100 KB.
        with (
            patch("descargador.infrastructure.urlopen",
                  side_effect=http.client.LineTooLong("header line")),
            self.assertRaises(DownloadError) as fallo,
        ):
            YtDlpDownloader._buscar_en_bandcamp(SearchQuery("ambient", source="bandcamp"))
        self.assertIn("Bandcamp", str(fallo.exception))

    def test_una_respuesta_cortada_a_medias_tambien(self):
        with (
            patch("descargador.infrastructure.urlopen",
                  side_effect=http.client.IncompleteRead(b"{")),
            self.assertRaises(DownloadError),
        ):
            YtDlpDownloader._buscar_en_hearthis(SearchQuery("lofi", source="hearthis"))

    def test_las_cabeceras_propias_se_suman_a_las_de_siempre(self):
        with patch("descargador.infrastructure.urlopen", return_value=_Json({})) as red:
            _consultar("https://api/x", "prueba", cabeceras={"Referer": "https://de/aqui"})
        peticion = red.call_args.args[0]
        self.assertEqual(peticion.get_header("Referer"), "https://de/aqui")
        self.assertIn("descargador", peticion.get_header("User-agent"))

    def test_buscar_la_portada_no_se_cae_por_eso(self):
        # Cada proveedor responde vacío en vez de reventar.
        with patch("descargador.infrastructure.urlopen",
                   side_effect=http.client.IncompleteRead(b"")):
            self.assertEqual(_portada_itunes("Artista", "Tema", 1200), [])


class JamendoTests(unittest.TestCase):
    """Jamendo: FLAC de lo que el artista deja bajar, con la clave de la app."""

    PISTA: ClassVar[dict] = {
        "id": "1886257", "name": "Tema libre", "artist_name": "Artista CC",
        "duration": 201, "image": "https://img/300.jpg", "audiodownload_allowed": True,
    }

    def setUp(self):
        entorno = patch.dict("os.environ", {"JAMENDO_CLIENT_ID": "clave-de-prueba"})
        entorno.start()
        self.addCleanup(entorno.stop)

    def test_solo_es_flac_lo_que_se_deja_bajar(self):
        self.assertEqual(calidad_jamendo(self.PISTA), AudioQuality("flac"))
        self.assertIsNone(calidad_jamendo(self.PISTA | {"audiodownload_allowed": False}))

    def test_la_busqueda_descarta_lo_que_no_se_puede_bajar(self):
        cerrada = self.PISTA | {"id": "2", "audiodownload_allowed": False}
        respuesta = _Json({"headers": {"status": "success"}, "results": [self.PISTA, cerrada]})
        with patch("descargador.infrastructure.urlopen", return_value=respuesta) as red:
            resultados = YtDlpDownloader._buscar_en_jamendo(SearchQuery("libre", source="jamendo"))
        self.assertEqual(len(resultados), 1)
        r = resultados[0]
        self.assertEqual(r.url, "https://www.jamendo.com/track/1886257")
        self.assertEqual(r.uploader, "Artista CC")
        self.assertEqual(r.quality, AudioQuality("flac"))
        pedido = red.call_args.args[0].full_url
        self.assertIn("client_id=clave-de-prueba", pedido)
        self.assertIn("audiodlformat=flac", pedido)

    def test_no_se_ensenian_mas_de_las_pedidas(self):
        muchas = [self.PISTA | {"id": str(i)} for i in range(30)]
        respuesta = _Json({"headers": {"status": "success"}, "results": muchas})
        with patch("descargador.infrastructure.urlopen", return_value=respuesta):
            resultados = YtDlpDownloader._buscar_en_jamendo(
                SearchQuery("libre", limit=5, source="jamendo"))
        self.assertEqual(len(resultados), 5)

    def test_sin_clave_se_explica_de_donde_sacarla(self):
        with (
            patch.dict("os.environ", {"JAMENDO_CLIENT_ID": ""}),
            patch("descargador.infrastructure.ARCHIVO_JAMENDO", Path("/no/existe.txt")),
            patch("descargador.infrastructure.urlopen") as red,
            self.assertRaises(DownloadError) as fallo,
        ):
            YtDlpDownloader._buscar_en_jamendo(SearchQuery("libre", source="jamendo"))
        self.assertIn("devportal.jamendo.com", str(fallo.exception))
        red.assert_not_called()

    def test_la_clave_tambien_sale_del_archivo(self):
        with tempfile.TemporaryDirectory() as carpeta:
            archivo = Path(carpeta) / "clave_jamendo.txt"
            archivo.write_text("  desde-archivo\n", encoding="utf-8")
            with (
                patch.dict("os.environ", {"JAMENDO_CLIENT_ID": ""}),
                patch("descargador.infrastructure.ARCHIVO_JAMENDO", archivo),
            ):
                self.assertEqual(clave_jamendo(), "desde-archivo")

    def test_una_clave_rechazada_se_dice(self):
        respuesta = _Json({"headers": {"status": "failed", "error_message": "Invalid client_id"}})
        with (
            patch("descargador.infrastructure.urlopen", return_value=respuesta),
            self.assertRaises(DownloadError) as fallo,
        ):
            YtDlpDownloader._buscar_en_jamendo(SearchQuery("libre", source="jamendo"))
        self.assertIn("Invalid client_id", str(fallo.exception))

    def test_la_fuente_se_acepta(self):
        self.assertEqual(SearchQuery("algo", source="jamendo").source, "jamendo")

    def test_se_baja_de_la_descarga_oficial_y_el_flac_es_lo_mejor(self):
        """La dirección que usa el motor para el FLAC respondía 404: medido de verdad."""
        formatos = formatos_jamendo("2277995")
        self.assertEqual(formatos[-1]["format_id"], "flac")
        self.assertEqual(formatos[-1]["url"],
                         "https://prod-1.storage.jamendo.com/download/track/2277995/flac/")
        self.assertEqual([f["quality"] for f in formatos], sorted(f["quality"] for f in formatos))
        self.assertTrue(all(f["vcodec"] == "none" for f in formatos))

    def test_sus_enlaces_van_por_el_extractor_que_baja_de_la_descarga(self):
        motor = Mock()
        _extraer(motor, "https://www.jamendo.com/track/2277995", download=False)
        self.assertEqual(motor.extract_info.call_args.kwargs["ie_key"], "JamendoDescarga")

    def test_el_motor_elige_el_flac_si_se_pide_sin_perdida_y_el_mp3_si_no(self):
        from yt_dlp import YoutubeDL

        info = {"id": "1", "title": "t", "formats": formatos_jamendo("1"),
                "extractor": "jamendo", "extractor_key": "Jamendo", "webpage_url": "https://x"}
        for formato, esperado in (("flac", "flac"), ("mp3", "mp32"), ("best", "mp32")):
            seleccion = YtDlpDownloader._seleccion_formato(
                DownloadOptions(audio_only=True, audio_format=formato))
            with YoutubeDL({"quiet": True, "format": seleccion}) as motor:
                elegido = motor.process_ie_result(dict(info), download=False)
            self.assertEqual(elegido["format_id"], esperado, msg=formato)


class ArchiveAmpliadoTests(unittest.TestCase):
    """El Archive: todo lo de licencia libre, y los 24 bits dichos al buscar."""

    def _buscar(self, *documentos):
        respuesta = _Json({"response": {"docs": list(documentos)}})
        with patch("descargador.infrastructure.urlopen", return_value=respuesta) as red:
            resultados = YtDlpDownloader._buscar_en_archive(SearchQuery("bach", source="archive"))
        return resultados, unquote_plus(red.call_args.args[0].full_url)

    def test_los_24_bits_se_saben_antes_de_bajar(self):
        resultados, _ = self._buscar(
            {"identifier": "hires", "title": "Goldberg", "creator": "Ishizaka",
             "format": ["24bit Flac", "Flac", "VBR MP3", "Metadata"]},
            {"identifier": "cd", "title": "Partita", "format": ["Flac", "Ogg Vorbis"]},
            {"identifier": "wav", "title": "Toma", "format": "WAVE"},
        )
        self.assertEqual([r.quality for r in resultados],
                         [AudioQuality("flac", bits=24), AudioQuality("flac"), AudioQuality("wav")])
        self.assertEqual(resultados[0].url, "https://archive.org/details/hires")

    def test_entra_lo_que_declara_una_licencia_libre_ademas_de_las_colecciones(self):
        _, consulta = self._buscar()
        self.assertIn("licenseurl:*creativecommons*", consulta)
        self.assertIn("licenseurl:*publicdomain*", consulta)
        # Con una barra dentro del comodín su buscador da error.
        self.assertNotIn("licenseurl:*/", consulta)
        self.assertIn("collection:(etree OR netlabels OR georgeblood)", consulta)
        # Los conciertos de etree no son «audio» para el Archive.
        self.assertIn("mediatype:(audio OR etree)", consulta)
        self.assertIn("format:24bit*", consulta)
        self.assertIn("fl[]=format", consulta, msg="sin el formato no se sabrían los 24 bits")

    def test_un_fallo_de_red_se_sigue_contando(self):
        with (
            patch("descargador.infrastructure.urlopen", side_effect=OSError("sin red")),
            self.assertRaises(DownloadError) as fallo,
        ):
            YtDlpDownloader._buscar_en_archive(SearchQuery("bach", source="archive"))
        self.assertIn("No se pudo buscar en el Archive", str(fallo.exception))


def _pagina_commons(titulo: str, *, indice: int = 1, mime: str = "audio/x-flac",
                    duracion: float = 300.0, licencia: str = "Public domain",
                    categorias: str = "Musopen", tamano: int = 40_000_000) -> dict:
    """Una página como las que da la búsqueda de Commons con «generator»."""
    nombre = titulo.partition(":")[2].replace(" ", "_")
    return {
        "pageid": indice, "ns": 6, "title": titulo, "index": indice,
        "imageinfo": [{
            "size": tamano, "width": 0, "height": 0, "duration": duracion, "mime": mime,
            "url": f"https://upload.wikimedia.org/wikipedia/commons/a/ab/{nombre}",
            "descriptionurl": f"https://commons.wikimedia.org/wiki/File:{nombre}",
            "extmetadata": {
                "LicenseShortName": {"value": licencia},
                "Artist": {"value": '<a href="//commons.wikimedia.org/wiki/User:M">Musopen</a>'},
                "ObjectName": {"value": Path(titulo.partition(":")[2]).stem},
                "Categories": {"value": categorias},
            },
        }],
    }


class CommonsTests(unittest.TestCase):
    """Wikimedia Commons: el original que se subió, solo con licencia libre."""

    FLAC = _pagina_commons("File:Beethoven - Symphony No. 5 - I. Allegro con brio.flac", indice=2)
    MP3 = _pagina_commons("File:Gymnopedie No 1.mp3", indice=1, mime="audio/mpeg",
                          duracion=200, licencia="CC BY-SA 4.0", tamano=4_800_000)

    def _buscar(self, *paginas, limite=10):
        respuesta = _Json({"batchcomplete": True, "query": {"pages": list(paginas)}})
        with patch("descargador.infrastructure.urlopen", return_value=respuesta) as red:
            resultados = YtDlpDownloader._buscar_en_commons(
                SearchQuery("beethoven", limit=limite, source="commons"))
        return resultados, red.call_args.args[0]

    def test_trae_el_original_con_su_calidad_y_en_orden_de_relevancia(self):
        resultados, _ = self._buscar(self.FLAC, self.MP3)
        # Con «generator» llegan desordenadas: manda «index».
        self.assertEqual([r.title for r in resultados],
                         ["Gymnopedie No 1", "Beethoven - Symphony No. 5 - I. Allegro con brio"])
        mp3, flac = resultados
        self.assertEqual(flac.quality, AudioQuality("flac"))
        # 4,8 MB en 200 s son 192 kb/s de media.
        self.assertEqual(mp3.quality, AudioQuality("mp3", 192.0))
        self.assertEqual(flac.url, "https://commons.wikimedia.org/wiki/File:"
                                   "Beethoven_-_Symphony_No._5_-_I._Allegro_con_brio.flac")
        self.assertEqual(flac.uploader, "Musopen", msg="sin el HTML del campo")
        self.assertEqual(flac.duration, 300.0)

    def test_fuera_pronunciaciones_efectos_midis_y_licencias_que_no_dejan(self):
        descartadas = (
            _pagina_commons("File:LL-Q1321 (spa)-Rodelar-agua.wav", mime="audio/wav", duracion=40),
            _pagina_commons("File:Agua.ogg", mime="application/ogg",
                            categorias="Spanish pronunciation|Lingua Libre"),
            _pagina_commons("File:Trueno.flac", duracion=12),
            _pagina_commons("File:Fuga.mid", mime="audio/midi"),
            _pagina_commons("File:Himno.ogg", mime="application/ogg", licencia="GFDL"),
            _pagina_commons("File:Logo sonoro.ogg", mime="application/ogg", licencia="Fair use"),
            _pagina_commons("File:Sin licencia.flac", licencia=""),
        )
        resultados, _ = self._buscar(*descartadas, self.FLAC)
        self.assertEqual([r.title for r in resultados],
                         ["Beethoven - Symphony No. 5 - I. Allegro con brio"])

    def test_las_licencias_que_dejan_bajar_y_compartir(self):
        for nombre in ("CC0", "CC0 1.0", "Public domain", "PD-old", "CC BY 4.0", "CC BY-SA 3.0",
                       "CC-BY-SA-2.5", "CC BY-SA 3.0 de"):
            self.assertTrue(LICENCIA_LIBRE.match(nombre), msg=nombre)
        for nombre in ("GFDL", "Fair use", "CC BY-NC 4.0", "CC BY-ND 4.0", "", "Copyrighted"):
            self.assertFalse(LICENCIA_LIBRE.match(nombre), msg=nombre)

    def test_se_presenta_con_su_nombre_y_no_como_un_navegador(self):
        _, peticion = self._buscar(self.FLAC)
        agente = peticion.get_header("User-agent")
        self.assertNotIn("Mozilla", agente, msg="fingir un navegador da 403")
        self.assertIn("github.com", agente)
        consulta = peticion.full_url
        self.assertIn("filetype%3Aaudio", consulta)
        self.assertIn("gsrnamespace=6", consulta)
        self.assertIn("extmetadata", consulta)

    def test_no_se_ensenian_mas_de_las_pedidas(self):
        muchas = [_pagina_commons(f"File:Tema {i}.flac", indice=i) for i in range(1, 20)]
        resultados, peticion = self._buscar(*muchas, limite=5)
        self.assertEqual(len(resultados), 5)
        self.assertIn("gsrlimit=15", peticion.full_url, msg="se piden de más por lo que se descarta")

    def test_un_ogg_dice_su_contenedor_y_no_un_codec_adivinado(self):
        calidad = calidad_commons("Canción.ogg", 6_000_000, 200)
        self.assertEqual(calidad, AudioQuality("ogg", 240.0))
        self.assertEqual(calidad_commons("Toma.wav"), AudioQuality("wav"))
        self.assertTrue(calidad_commons("Toma.wav").lossless)

    #: Lo que da el extractor del motor para un FLAC: el original sin
    #: «vcodec» y las copias de Commons, que sí lo traen.
    DEL_MOTOR: ClassVar[list] = [
        {"url": "https://upload.wikimedia.org/wikipedia/commons/a/ab/Tema.flac", "format_id": "source",
         "quality": 10, "width": 0, "height": 0, "filesize": 30_000_000},
        {"url": "https://upload.wikimedia.org/transcoded/a/ab/Tema.flac/Tema.flac.ogg", "tbr": 112,
         "ext": "ogg", "vcodec": "none", "acodec": "vorbis"},
        {"url": "https://upload.wikimedia.org/transcoded/a/ab/Tema.flac/Tema.flac.mp3", "tbr": 128,
         "ext": "mp3"},
    ]

    def test_se_queda_solo_con_el_original_y_es_audio(self):
        formatos = formatos_commons([dict(f) for f in self.DEL_MOTOR], 240)
        self.assertEqual(len(formatos), 1, msg="las copias son recompresiones del mismo archivo")
        original = formatos[0]
        self.assertEqual((original["ext"], original["acodec"], original["vcodec"]), ("flac", "flac", "none"))
        self.assertEqual(original["abr"], 1000.0)

    def test_el_motor_baja_el_original_pida_lo_que_se_pida(self):
        """Con el extractor tal cual, «ba/b» elegía la copia Ogg: medido en local."""
        from yt_dlp import YoutubeDL

        info = {"id": "1", "title": "t", "formats": formatos_commons([dict(f) for f in self.DEL_MOTOR]),
                "extractor": "wikimedia.org", "extractor_key": "Wikimedia", "webpage_url": "https://x"}
        for formato in ("flac", "mp3", "best"):
            seleccion = YtDlpDownloader._seleccion_formato(
                DownloadOptions(audio_only=True, audio_format=formato))
            with YoutubeDL({"quiet": True, "format": seleccion}) as motor:
                elegido = motor.process_ie_result(dict(info), download=False)
            self.assertEqual(elegido["format_id"], "source", msg=formato)
            self.assertEqual(calidad_de(elegido).codec, "flac")

    def test_un_video_de_commons_se_deja_como_viene(self):
        video = [
            {"url": "https://upload.wikimedia.org/a/b/Clip.webm", "format_id": "source",
             "width": 1280, "height": 720},
            {"url": "https://upload.wikimedia.org/t/Clip.webm.480p.vp9.webm", "height": 480,
             "vcodec": "vp9", "acodec": "opus"},
        ]
        self.assertEqual(formatos_commons(video), video)

    def test_un_midi_se_deja_con_la_copia_que_suena(self):
        """Un MIDI no es audio grabado: solo suena la copia que sintetiza Commons."""
        midi = [
            {"url": "https://upload.wikimedia.org/a/b/Fuga.mid", "format_id": "source"},
            {"url": "https://upload.wikimedia.org/t/Fuga.mid.mp3", "format_id": "mp3",
             "vcodec": "none", "acodec": "mp3"},
        ]
        self.assertEqual(formatos_commons(midi), midi)

    def test_un_error_de_la_api_se_dice_y_no_parece_que_no_haya_nada(self):
        respuesta = _Json({"error": {"code": "maxlag", "info": "Waiting for a database server"}})
        with (
            patch("descargador.infrastructure.urlopen", return_value=respuesta),
            self.assertRaises(DownloadError) as fallo,
        ):
            YtDlpDownloader._buscar_en_commons(SearchQuery("beethoven", source="commons"))
        self.assertIn("Waiting for a database server", str(fallo.exception))

    def test_sus_enlaces_van_por_el_extractor_que_baja_el_original(self):
        motor = Mock()
        _extraer(motor, "https://commons.wikimedia.org/wiki/File:Tema.flac", download=False)
        self.assertEqual(motor.extract_info.call_args.kwargs["ie_key"], "CommonsOriginal")

    def test_la_fuente_se_acepta_y_da_canciones_sueltas(self):
        self.assertEqual(SearchQuery("algo", source="commons").source, "commons")
        self.assertNotIn("commons", FUENTES_DE_LISTAS)


class YtMusicErroresTests(unittest.TestCase):
    def test_un_fallo_de_busqueda_llega_en_castellano_y_sin_texto_del_motor(self):
        from yt_dlp.utils import DownloadError as FalloMotor

        with patch("yt_dlp.YoutubeDL") as clase:
            clase.return_value.__enter__.return_value.extract_info.side_effect = FalloMotor(
                'ERROR: query "bad bunny" page 1: Unable to download API page; please report this issue')
            with self.assertRaises(DownloadError) as fallo:
                YtDlpDownloader().search(SearchQuery("bad bunny", source="ytmusic"))
        mensaje = str(fallo.exception)
        self.assertIn("YouTube Music", mensaje)
        self.assertNotIn("report", mensaje)


class _Crudo(_Json):
    """Una respuesta HTTP con el texto tal cual, aunque no sea JSON válido."""

    def __init__(self, texto: str):
        self._datos = texto.encode()


class CcMixterTests(unittest.TestCase):
    """ccMixter: la mezcla en MP3, con todas las manías de su API."""

    SUBIDA: ClassVar[dict] = {
        "upload_id": 63345, "upload_name": "Sunset Groove", "user_name": "admiralbob77",
        "user_real_name": "Admiral Bob", "license_name": "Attribution (4.0)",
        "license_url": "http://creativecommons.org/licenses/by/4.0/",
        "file_page_url": "https://ccmixter.org/files/admiralbob77/63345",
        "files": [
            {"download_url": "https://ccmixter.org/content/admiralbob77/samples.zip",
             "file_rawsize": 30_000_000, "file_format_info": {"media-type": "archive", "default-ext": "zip"},
             "file_extra": {"type": "samples"}},
            {"download_url": "https://ccmixter.org/content/admiralbob77/voz.flac",
             "file_rawsize": 40_000_000, "file_extra": {"type": "pella"},
             "file_format_info": {"media-type": "audio", "default-ext": "flac", "sr": "48k", "ps": "3:16"}},
            {"download_url": "https://ccmixter.org/content/admiralbob77/Sunset_Groove.mp3",
             "file_rawsize": 7_900_000, "file_extra": {},
             "file_format_info": {"media-type": "audio", "format-name": "audio-mp3-mp3",
                                  "default-ext": "mp3", "mime_type": "audio/mpeg", "sr": "44k",
                                  "ch": "stereo", "ps": "3:16", "br": "CBR"}},
        ],
    }

    def _buscar(self, respuesta, texto="groove", limite=10):
        with patch("descargador.infrastructure.urlopen", side_effect=respuesta) as red:
            resultados = YtDlpDownloader._buscar_en_ccmixter(
                SearchQuery(texto, limit=limite, source="ccmixter"))
        return resultados, [c.args[0] for c in red.call_args_list]

    def test_la_cancion_es_la_mezcla_y_no_las_muestras_ni_la_voz(self):
        resultados, _ = self._buscar([_Json([self.SUBIDA])])
        r = resultados[0]
        self.assertEqual(r.url, "https://ccmixter.org/files/admiralbob77/63345")
        self.assertEqual(r.uploader, "Admiral Bob")
        self.assertEqual(r.duration, 196)
        # 7,9 MB en 3:16 dan 322 kb/s: lo que sobra es la cabecera, y en un
        # MP3 constante se redondea al estándar.
        self.assertEqual(r.quality, AudioQuality("mp3", 320.0, 44100))

    def test_una_a_cappella_subida_como_tal_tambien_vale(self):
        solo_voz = {**self.SUBIDA, "files": self.SUBIDA["files"][:2]}
        self.assertEqual(archivo_ccmixter(solo_voz)["download_url"],
                         "https://ccmixter.org/content/admiralbob77/voz.flac")
        self.assertIsNone(archivo_ccmixter({**self.SUBIDA, "files": self.SUBIDA["files"][:1]}))

    def test_se_piden_pocas_y_con_la_procedencia_que_exige(self):
        _, peticiones = self._buscar([_Json([])], limite=25)
        self.assertIn("limit=10", peticiones[0].full_url, msg="más rompe la cabecera X-JSON")
        self.assertEqual(peticiones[0].get_header("Referer"), "https://ccmixter.org/")

    def test_si_la_cabecera_no_cabe_se_pide_la_mitad(self):
        _, peticiones = self._buscar([http.client.LineTooLong("header line"), _Json([self.SUBIDA])])
        self.assertEqual(len(peticiones), 2)
        self.assertIn("limit=5", peticiones[1].full_url)

    def test_si_nunca_cabe_se_cuenta_como_error_nuestro(self):
        siempre = itertools.repeat(http.client.LineTooLong("header line"))
        with self.assertRaises(DownloadError) as fallo:
            self._buscar(siempre)
        self.assertIn("ccMixter", str(fallo.exception))

    def test_su_json_roto_se_arregla(self):
        # Ceros a la izquierda en el bpm y un carácter de control en un texto.
        crudo = ('[{"upload_id": 63345, "upload_name": "Sunset\x01 Groove", "user_name": "admiralbob77",'
                 ' "upload_extra": {"bpm": 090, "nada": 0, "medio": 0.5},'
                 ' "files": ' + json.dumps(self.SUBIDA["files"]) + "}]")
        resultados, _ = self._buscar([_Crudo(crudo)])
        self.assertEqual(len(resultados), 1)
        datos = json_ccmixter(crudo)[0]["upload_extra"]
        self.assertEqual(datos, {"bpm": 90, "nada": 0, "medio": 0.5})

    def test_lo_que_no_se_entiende_se_dice(self):
        with self.assertRaises(DownloadError):
            self._buscar([_Crudo("Illegal")])

    def test_una_comilla_al_final_no_llega_a_su_servidor(self):
        _, peticiones = self._buscar([_Json([])], texto="rock'")
        self.assertIn("search=rock&", peticiones[0].full_url)
        _, peticiones = self._buscar([_Json([])], texto="don't stop")
        self.assertIn("search=don%27t+stop", peticiones[0].full_url)

    def test_el_motor_recibe_la_mezcla_con_su_procedencia(self):
        info = info_ccmixter(self.SUBIDA)
        self.assertEqual(info["id"], "63345")
        self.assertEqual(info["license"], "Attribution (4.0)")
        formato = info["formats"][0]
        self.assertEqual(formato["url"], "https://ccmixter.org/content/admiralbob77/Sunset_Groove.mp3")
        self.assertEqual((formato["ext"], formato["acodec"], formato["vcodec"]), ("mp3", "mp3", "none"))
        self.assertEqual(formato["http_headers"], {"Referer": "https://ccmixter.org/"})

    def test_el_extractor_lee_su_api_sin_tocar_la_red(self):
        from yt_dlp.utils import YoutubeDLError

        url = "https://ccmixter.org/files/admiralbob77/63345"
        extractor = _extractor_ccmixter()()
        crudo = json.dumps([self.SUBIDA]).replace('"upload_id": 63345', '"upload_id": 063345')
        with patch.object(extractor, "_download_webpage", return_value=crudo) as api:
            info = extractor._real_extract(url)
        self.assertEqual(api.call_args.kwargs["query"], {"f": "json", "ids": "63345"})
        self.assertEqual(info["title"], "Sunset Groove")
        self.assertEqual(info["webpage_url"], url)
        with (
            patch.object(extractor, "_download_webpage", return_value="[]"),
            self.assertRaises(YoutubeDLError),
        ):
            extractor._real_extract(url)

    def test_sus_enlaces_van_por_el_extractor_propio(self):
        motor = Mock()
        _extraer(motor, "https://ccmixter.org/files/admiralbob77/63345", download=False)
        self.assertEqual(motor.extract_info.call_args.kwargs["ie_key"], "CcMixter")

    def test_la_fuente_se_acepta_y_da_canciones_sueltas(self):
        self.assertEqual(SearchQuery("algo", source="ccmixter").source, "ccmixter")
        self.assertNotIn("ccmixter", FUENTES_DE_LISTAS)


def _enlace_ytmusic(tipo: str, ident: str) -> dict:
    """A dónde lleva un trozo de texto de una fila de YouTube Music."""
    return {"browseEndpoint": {"browseId": ident, "browseEndpointContextSupportedConfigs": {
        "browseEndpointContextMusicConfig": {"pageType": f"MUSIC_PAGE_TYPE_{tipo}"}}}}


class YoutubeMusicTests(unittest.TestCase):
    """YouTube Music: solo canciones, con artista y carátula oficiales."""

    PUNTO = " " + chr(0x2022) + " "

    #: Una fila de la sección de canciones, como la sirve su web.
    FILA: ClassVar[dict] = {
        "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [
            {"url": "https://lh3.googleusercontent.com/abc=w60-h60-l90-rj", "width": 60, "height": 60},
            {"url": "https://lh3.googleusercontent.com/abc=w120-h120-l90-rj", "width": 120, "height": 120},
        ]}}},
        "flexColumns": [
            {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Despacito"}]}}},
            {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                {"text": "Luis Fonsi", "navigationEndpoint": _enlace_ytmusic("ARTIST", "UC1")},
                {"text": " & "},
                {"text": "Daddy Yankee", "navigationEndpoint": _enlace_ytmusic("ARTIST", "UC2")},
                {"text": PUNTO},
                {"text": "VIDA", "navigationEndpoint": _enlace_ytmusic("ALBUM", "MPREb_1")},
                {"text": PUNTO},
                {"text": "3:48"},
            ]}}},
        ],
        "playlistItemData": {"videoId": "kJQP7kiw5Fk"},
    }

    def test_de_la_fila_salen_artista_album_duracion_y_caratula_grande(self):
        datos = datos_ytmusic(self.FILA)
        self.assertEqual(datos["artist"], "Luis Fonsi & Daddy Yankee")
        self.assertEqual(datos["uploader"], "Luis Fonsi & Daddy Yankee")
        self.assertEqual(datos["album"], "VIDA")
        self.assertEqual(datos["duration"], 228)
        self.assertEqual(datos["thumbnails"][0]["url"],
                         "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj")

    def test_un_artista_sin_pagina_propia_tambien_sale(self):
        fila = json.loads(json.dumps(self.FILA))
        trozos = fila["flexColumns"][1]["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]
        fila["flexColumns"][1]["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"] = [
            {"text": "Grupo Local"}, *trozos[3:]]
        self.assertEqual(datos_ytmusic(fila)["artist"], "Grupo Local")
        # Y una fila rara no rompe nada: solo no aporta.
        self.assertEqual(datos_ytmusic({}), {})

    def test_el_resultado_lleva_lo_oficial(self):
        entrada = _extractor_ytmusic()()._music_reponsive_list_entry(self.FILA)
        r = YtDlpDownloader._resultado(entrada)
        self.assertEqual(r.title, "Despacito")
        self.assertEqual(r.uploader, "Luis Fonsi & Daddy Yankee")
        self.assertEqual(r.url, "https://music.youtube.com/watch?v=kJQP7kiw5Fk")
        self.assertEqual(r.duration, 228)
        self.assertIn("w544-h544", r.thumbnail)

    def test_se_busca_en_la_seccion_de_canciones_y_solo_las_pedidas(self):
        entrada = _extractor_ytmusic()()._music_reponsive_list_entry(self.FILA)
        with patch("yt_dlp.YoutubeDL") as clase:
            motor = clase.return_value.__enter__.return_value
            motor.extract_info.return_value = {"entries": [entrada, None, entrada]}
            resultados = YtDlpDownloader().search(SearchQuery("bad bunny", limit=2, source="ytmusic"))
        self.assertEqual(motor.extract_info.call_args.args[0],
                         "https://music.youtube.com/search?q=bad+bunny#songs")
        self.assertEqual(motor.extract_info.call_args.kwargs["ie_key"], "YoutubeMusicCanciones")
        opciones = clase.call_args.args[0]
        self.assertEqual(opciones["playlistend"], 2)
        self.assertEqual(opciones["extract_flat"], "in_playlist")
        self.assertEqual([r.title for r in resultados], ["Despacito", "Despacito"])

    def test_un_fallo_del_motor_se_cuenta(self):
        from yt_dlp.utils import ExtractorError

        with patch("yt_dlp.YoutubeDL") as clase:
            clase.return_value.__enter__.return_value.extract_info.side_effect = ExtractorError("caido")
            with self.assertRaises(DownloadError) as fallo:
                YtDlpDownloader().search(SearchQuery("algo", source="ytmusic"))
        self.assertIn("YouTube Music", str(fallo.exception))

    def test_la_fuente_se_acepta_y_su_portada_se_trata_como_la_de_youtube(self):
        self.assertEqual(SearchQuery("algo", source="ytmusic").source, "ytmusic")
        self.assertNotIn("ytmusic", PREFIJOS_BUSQUEDA)
        self.assertTrue(necesita_portada_oficial("https://music.youtube.com/watch?v=kJQP7kiw5Fk"))


class CapitulosTests(unittest.TestCase):
    """Partir un álbum o un mix en una pista por capítulo."""

    def test_solo_en_audio_y_sin_fragmento(self):
        self.assertTrue(DownloadOptions(audio_only=True, split_chapters=True).split_chapters)
        with self.assertRaises(DownloadError):
            DownloadOptions(split_chapters=True)
        with self.assertRaises(DownloadError):
            DownloadOptions(audio_only=True, split_chapters=True, section=(0.0, 30.0))

    def test_se_parte_lo_ultimo_para_heredar_la_caratula(self):
        pps = YtDlpDownloader._postprocesadores(
            DownloadOptions(audio_only=True, split_chapters=True), caratula=True)
        claves = [pp["key"] for pp in pps]
        self.assertEqual(claves[-1], "FFmpegSplitChapters")
        self.assertLess(claves.index("EmbedThumbnail"), claves.index("FFmpegSplitChapters"))
        sin = YtDlpDownloader._postprocesadores(DownloadOptions(audio_only=True))
        self.assertNotIn("FFmpegSplitChapters", [pp["key"] for pp in sin])

    def test_cada_pista_se_llama_artista_tema(self):
        self.assertIn("%(section_title)s", PLANTILLA_CAPITULO)
        self.assertIn("%(section_number)02d", PLANTILLA_CAPITULO)
        self.assertTrue(PLANTILLA_CAPITULO.startswith("%(artist,uploader|Varios)s - "))

    def _album(self, carpeta: Path) -> tuple[Path, list[dict]]:
        entero = carpeta / "Disco [x].opus"
        entero.write_bytes(b"entero")
        capitulos = []
        for n, titulo in enumerate(("Uno", "Dos"), start=1):
            ruta = carpeta / f"Grupo - {titulo} [x-0{n}].opus"
            ruta.write_bytes(b"trozo")
            capitulos.append({"filepath": str(ruta), "title": titulo})
        return entero, capitulos

    def test_el_entero_se_cambia_por_sus_pistas_con_su_nombre(self):
        etiquetadas = []

        def etiquetar(origen, destino, **datos):
            etiquetadas.append(datos)
            shutil.copy(origen, destino)

        with tempfile.TemporaryDirectory() as carpeta:
            entero, capitulos = self._album(Path(carpeta))
            info = {"artist": "Grupo", "title": "Disco"}
            with patch("descargador.infrastructure.escribir_etiquetas", side_effect=etiquetar):
                # yt-dlp avisa dos veces: no por eso salen pistas repetidas.
                pistas = YtDlpDownloader._quedarse_con_capitulos(
                    (entero.resolve(),), capitulos + capitulos, info)
            self.assertEqual([p.name for p in pistas], ["Grupo - Uno [x-01].opus", "Grupo - Dos [x-02].opus"])
            self.assertFalse(entero.exists(), msg="el entero sobra una vez partido")
            self.assertEqual([e["titulo"] for e in etiquetadas], ["Uno", "Dos"])
            self.assertEqual([e["pista"] for e in etiquetadas], [1, 2])
            self.assertTrue(all(e["album"] == "Disco" and e["artista"] == "Grupo" for e in etiquetadas))
            self.assertTrue(all(e["sin_capitulos"] for e in etiquetadas))

    def test_sin_capitulos_queda_el_entero(self):
        with tempfile.TemporaryDirectory() as carpeta:
            entero, capitulos = self._album(Path(carpeta))
            pistas = YtDlpDownloader._quedarse_con_capitulos((entero,), capitulos[:1], {})
            self.assertEqual(pistas, (entero,))
            self.assertTrue(entero.exists())

    def test_un_fallo_al_etiquetar_no_pierde_la_pista(self):
        with tempfile.TemporaryDirectory() as carpeta:
            entero, capitulos = self._album(Path(carpeta))
            with patch("descargador.infrastructure.escribir_etiquetas",
                       side_effect=DownloadError("ffmpeg")):
                pistas = YtDlpDownloader._quedarse_con_capitulos((entero,), capitulos, {})
            self.assertEqual(len(pistas), 2)
            self.assertTrue(all(p.exists() for p in pistas))

    def test_la_consola_lo_ofrece_con_una_bandera(self):
        args = crear_parser().parse_args(["https://example.com/v", "-a", "--capitulos"])
        self.assertTrue(construir_opciones(args).split_chapters)

    def test_el_puente_del_movil_lo_pide_solo_en_audio_y_sin_trozo(self):
        import importlib.util

        ruta = Path("movil/android/app/src/main/python/puente.py")
        spec = importlib.util.spec_from_file_location("puente_prueba", ruta)
        assert spec and spec.loader
        puente = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(puente)
        pedidas = []

        class Caso:
            def __init__(self, _motor):
                pass

            def execute(self, _url, _carpeta, opciones):
                pedidas.append(opciones)
                return DownloadResult(())

        with patch.object(puente, "DownloadVideo", Caso):
            puente.descargar("https://y/1", "/tmp", True, 0, "best", por_capitulos=True)
            puente.descargar("https://y/1", "/tmp", False, 0, "best", por_capitulos=True)
            puente.descargar("https://y/1", "/tmp", True, 0, "best", fragmento="0:10-0:20",
                             por_capitulos=True)
        self.assertEqual([o.split_chapters for o in pedidas], [True, False, False])

    def test_las_etiquetas_van_tambien_en_la_pista_de_audio(self):
        """En Opus y OGG el título vive en la pista: solo en la cabecera no cambiaba."""
        argumentos = argumentos_etiquetas(titulo="Tema", artista="Grupo", album="Disco", pista=3)
        self.assertIn("-metadata:s:a:0", argumentos)
        for valor in ("title=Tema", "artist=Grupo", "album=Disco", "track=3"):
            self.assertEqual(argumentos.count(valor), 2, msg=valor)
        self.assertNotIn("album=", " ".join(argumentos_etiquetas(titulo="T", artista="A")))


class HearthisPodcastsTests(unittest.TestCase):
    """hearthis.at y los podcasts: lo que dicen sus API tal cual se midió."""

    def test_hearthis_da_el_enlace_de_la_pista(self):
        respuesta = _Json([
            {"title": "LET'S FLY AWAY", "user": {"username": "Michael Thompson"}, "duration": "4816",
             "permalink_url": "https://hearthis.at/yhwdxbjp/lets-fly-away/",
             "artwork_url": "https://img/a.jpg"},
            {"title": "Sin enlace"},
        ])
        with patch("descargador.infrastructure.urlopen", return_value=respuesta) as red:
            r = YtDlpDownloader._buscar_en_hearthis(SearchQuery("lofi", source="hearthis"))
        self.assertEqual(len(r), 1)
        self.assertEqual(r[0].url, "https://hearthis.at/yhwdxbjp/lets-fly-away/")
        self.assertEqual(r[0].duration, 4816)
        self.assertIn("t=lofi", red.call_args.args[0].full_url)

    def test_un_podcast_es_su_rss_y_se_abre_como_lista(self):
        respuesta = _Json({"results": [
            {"collectionName": "Podcast de Historia Deconstruida", "artistName": "Gabriel Rodríguez",
             "feedUrl": "https://feeds.ivoox.com/feed_fg_f1140169_filtro_1.xml",
             "artworkUrl600": "https://img/600.jpg"},
            {"collectionName": "Sin RSS"},
        ]})
        with patch("descargador.infrastructure.urlopen", return_value=respuesta) as red:
            r = YtDlpDownloader._buscar_podcasts(SearchQuery("historia", source="podcasts"))
        self.assertEqual([p.url for p in r], ["https://feeds.ivoox.com/feed_fg_f1140169_filtro_1.xml"])
        self.assertEqual(r[0].thumbnail, "https://img/600.jpg")
        self.assertIn("media=podcast", red.call_args.args[0].full_url)
        self.assertIn("podcasts", FUENTES_DE_LISTAS)

    PROGRAMA = "https://feeds.ivoox.com/feed_fg_f1140169_filtro_1.xml"
    EPISODIO = "https://www.ivoox.com/mozart_mf_175346932_feed_1.mp3#__youtubedl_smuggle=%7B%22a%22%7D"

    def test_el_episodio_recuerda_su_programa(self):
        enlace = enlace_de_episodio(self.PROGRAMA, self.EPISODIO)
        self.assertTrue(enlace.startswith(self.PROGRAMA))
        self.assertEqual(partir_episodio(enlace), (self.PROGRAMA, self.EPISODIO))
        self.assertIsNone(partir_episodio("https://www.youtube.com/watch?v=x"))
        # Sigue siendo una dirección que el dominio acepta.
        self.assertEqual(DownloadRequest(enlace, Path(".")).url, enlace)

    def test_se_baja_desde_el_programa_y_conserva_el_titulo(self):
        """Suelto, el motor lo llamaba «micro1elizabeth...-ivoox16758032»."""
        entrada = {"_type": "url_transparent", "url": self.EPISODIO, "title": "Wolfgang Amadeus Mozart"}
        motor = Mock()
        motor.extract_info.return_value = {"_type": "playlist", "entries": iter([
            {"_type": "url_transparent", "url": "https://otro/episodio.mp3", "title": "Otro"}, entrada])}
        motor.process_ie_result.side_effect = lambda e, download: {**e, "_type": "video"}
        info = _extraer(motor, enlace_de_episodio(self.PROGRAMA, self.EPISODIO), download=False)
        self.assertEqual(motor.extract_info.call_args.args[0], self.PROGRAMA)
        self.assertEqual(info["title"], "Wolfgang Amadeus Mozart")
        # Sin procesar se devuelve la entrada, que procesa luego la descarga.
        motor.extract_info.return_value = {"entries": [entrada]}
        crudo = _extraer(motor, enlace_de_episodio(self.PROGRAMA, self.EPISODIO), download=False,
                         process=False)
        self.assertEqual(crudo["title"], "Wolfgang Amadeus Mozart")
        # Un identificador corto y fijo, no la dirección entera en el nombre.
        self.assertRegex(crudo["id"], r"^ep-[0-9a-f]{10}$")
        self.assertEqual(crudo["id"], info["id"])

    def test_un_episodio_retirado_se_dice(self):
        motor = Mock()
        motor.extract_info.return_value = {"entries": []}
        with self.assertRaises(DownloadError):
            _extraer(motor, enlace_de_episodio(self.PROGRAMA, self.EPISODIO), download=False)

    def test_la_lista_de_un_rss_da_enlaces_que_conservan_el_titulo(self):
        info = {"_type": "playlist", "title": "Historia", "extractor_key": "Generic", "entries": [
            {"_type": "url_transparent", "url": self.EPISODIO, "title": "Mozart", "duration": 2166}]}
        with patch("yt_dlp.YoutubeDL") as clase:
            clase.return_value.__enter__.return_value.extract_info.return_value = info
            lista = YtDlpDownloader().playlist(self.PROGRAMA)
        self.assertEqual(lista.items[0].title, "Mozart")
        self.assertEqual(partir_episodio(lista.items[0].url), (self.PROGRAMA, self.EPISODIO))

    def test_cada_pista_de_un_album_del_archive_apunta_a_su_archivo(self):
        """Medido en la prueba de red: apuntaban a la página del álbum entero."""
        info = {"_type": "playlist", "title": "The Open Goldberg Variations", "extractor_key": "ArchiveOrg",
                "webpage_url": "https://archive.org/details/OpenGoldbergVariations",
                "entries": [{"id": "OpenGoldbergVariations/05 Variatio 4 a 1 Clav.flac",
                             "title": "Variatio 4",
                             "webpage_url": "https://archive.org/details/OpenGoldbergVariations"}]}
        with patch("yt_dlp.YoutubeDL") as clase:
            clase.return_value.__enter__.return_value.extract_info.return_value = info
            lista = YtDlpDownloader().playlist("https://archive.org/details/OpenGoldbergVariations")
        self.assertEqual(lista.items[0].url, "https://archive.org/details/OpenGoldbergVariations/"
                                             "05%20Variatio%204%20a%201%20Clav.flac")

    def test_un_mas_en_el_nombre_del_archive_no_se_vuelve_espacio(self):
        from urllib.parse import unquote_plus
        enlace = enlace_de_archive("album/Tema A+B.flac")
        self.assertEqual(unquote_plus(enlace.split("/details/")[1]), "album/Tema A+B.flac")

    def test_las_dos_fuentes_se_aceptan(self):
        for fuente in ("hearthis", "podcasts"):
            self.assertEqual(SearchQuery("algo", source=fuente).source, fuente)


class CabeceraTests(unittest.TestCase):
    """Los bits y la frecuencia salen del archivo, no de la web."""

    def _escribir(self, datos: bytes) -> Path:
        carpeta = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, carpeta, ignore_errors=True)
        ruta = carpeta / "tema.bin"
        ruta.write_bytes(datos)
        return ruta

    @staticmethod
    def _flac(hz: int, bits: int, canales: int = 2) -> bytes:
        """Un FLAC minimo: la firma y el bloque STREAMINFO."""
        # STREAMINFO: 10 bytes de tamanos y luego frecuencia, canales y bits.
        empaquetado = (hz << 44) | ((canales - 1) << 41) | ((bits - 1) << 36)
        info = bytes(10) + empaquetado.to_bytes(8, "big") + bytes(16)
        return b"fLaC" + b"\x80\x00\x00\x22" + info

    def test_flac_de_24_bits_a_48_khz(self):
        ruta = self._escribir(self._flac(48000, 24))
        self.assertEqual(cabecera_sin_perdida(ruta), (48000, 24))

    def test_wav_de_cd(self):
        fmt = (1).to_bytes(2, "little") + (2).to_bytes(2, "little") + (44100).to_bytes(4, "little")
        fmt += (176400).to_bytes(4, "little") + (4).to_bytes(2, "little") + (16).to_bytes(2, "little")
        datos = b"RIFF" + (36).to_bytes(4, "little") + b"WAVE" + b"fmt " + (16).to_bytes(4, "little") + fmt
        self.assertEqual(cabecera_sin_perdida(self._escribir(datos)), (44100, 16))

    def test_un_mp3_no_tiene_cabecera_sin_perdida(self):
        self.assertIsNone(cabecera_sin_perdida(self._escribir(b"ID3\x04" + bytes(100))))

    def test_la_calidad_bajada_se_completa_con_el_archivo(self):
        ruta = self._escribir(self._flac(96000, 24))
        calidad = YtDlpDownloader._calidad_bajada({"acodec": "flac", "ext": "flac"}, (ruta,))
        self.assertEqual(calidad, AudioQuality("flac", None, 96000, 24))


class CalidadDeArchivoTests(unittest.TestCase):
    """La calidad de un archivo propio, sin saber de donde salio."""

    _escribir = CabeceraTests._escribir
    _flac = staticmethod(CabeceraTests._flac)

    @staticmethod
    def _con_mutagen(clase: str, **info):
        """Un mutagen de mentira que devuelve un archivo de la [clase] dada."""
        archivo = type(clase, (), {})()
        archivo.info = types.SimpleNamespace(**info)
        return patch.dict("sys.modules", {"mutagen": types.SimpleNamespace(File=lambda ruta: archivo)})

    def test_un_flac_dice_su_frecuencia_y_sus_bits_sin_necesitar_nada_mas(self):
        ruta = self._escribir(self._flac(96000, 24))
        with patch.dict("sys.modules", {"mutagen": None}):
            self.assertEqual(calidad_de_archivo(ruta), AudioQuality("flac", None, 96000, 24))

    def test_un_wav_de_cd(self):
        fmt = (1).to_bytes(2, "little") + (2).to_bytes(2, "little") + (44100).to_bytes(4, "little")
        fmt += (176400).to_bytes(4, "little") + (4).to_bytes(2, "little") + (16).to_bytes(2, "little")
        datos = b"RIFF" + (36).to_bytes(4, "little") + b"WAVE" + b"fmt " + (16).to_bytes(4, "little") + fmt
        self.assertEqual(calidad_de_archivo(self._escribir(datos)), AudioQuality("wav", None, 44100, 16))

    def test_un_mp3_dice_su_bitrate_redondeado(self):
        ruta = self._escribir(b"ID3\x04" + bytes(100))
        with self._con_mutagen("MP3", sample_rate=44100, bitrate=319_812):
            self.assertEqual(calidad_de_archivo(ruta), AudioQuality("mp3", 319.8, 44100, None))

    def test_un_m4a_es_aac_salvo_que_sea_alac(self):
        ruta = self._escribir(bytes(64))
        with self._con_mutagen("MP4", codec="mp4a.40.2", sample_rate=44100, bitrate=256_000):
            self.assertEqual(calidad_de_archivo(ruta), AudioQuality("aac", 256.0, 44100, None))
        with self._con_mutagen("MP4", codec="alac", sample_rate=96000, bitrate=2_300_000, bits_per_sample=24):
            self.assertEqual(calidad_de_archivo(ruta), AudioQuality("alac", None, 96000, 24))

    def test_opus_y_vorbis(self):
        ruta = self._escribir(bytes(64))
        with self._con_mutagen("OggOpus", sample_rate=48000, bitrate=128_000):
            self.assertEqual(calidad_de_archivo(ruta), AudioQuality("opus", 128.0, 48000, None))
        with self._con_mutagen("OggVorbis", sample_rate=44100, bitrate=0):
            self.assertEqual(calidad_de_archivo(ruta), AudioQuality("vorbis", None, 44100, None))

    def test_lo_que_no_se_sabe_medir_se_queda_sin_etiqueta(self):
        ruta = self._escribir(bytes(64))
        with self._con_mutagen("WavPack", sample_rate=44100, bitrate=900_000):
            self.assertIsNone(calidad_de_archivo(ruta))
        with patch.dict("sys.modules", {"mutagen": types.SimpleNamespace(File=lambda r: None)}):
            self.assertIsNone(calidad_de_archivo(ruta))
        with patch.dict("sys.modules", {"mutagen": None}):  # sin mutagen
            self.assertIsNone(calidad_de_archivo(ruta))
        self.assertIsNone(calidad_de_archivo(ruta.parent / "no_existe.mp3"))


class ExtensionMiniaturaTests(unittest.TestCase):
    """Una miniatura con la extensión de otro formato tumbaba la descarga.

    hearthis sirve JPEG con nombre «.png»: FFmpeg la abría como PNG al pasarla a
    JPEG para incrustarla y fallaba la descarga entera, con el audio ya bajado.
    """

    JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 12
    PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 8

    def test_un_jpeg_con_nombre_png_pasa_a_jpg(self):
        with tempfile.TemporaryDirectory() as carpeta:
            disfrazada = Path(carpeta) / "Mezcla [1].temp.png"
            disfrazada.write_bytes(self.JPEG)
            final = str(Path(carpeta) / "Mezcla [1].png")
            info = {
                "thumbnails": [{"url": "https://x/a.png", "filepath": str(disfrazada)}],
                "__files_to_move": {str(disfrazada): final},
            }

            cambiadas = corregir_extensiones_miniaturas(info)

            nueva = str(Path(carpeta) / "Mezcla [1].temp.jpg")
            self.assertEqual(cambiadas, [nueva])
            self.assertEqual(info["thumbnails"][0]["filepath"], nueva)
            self.assertTrue(Path(nueva).is_file())
            self.assertFalse(disfrazada.exists())
            self.assertEqual(info["__files_to_move"], {nueva: str(Path(carpeta) / "Mezcla [1].jpg")})

    def test_lo_que_ya_cuadra_o_no_se_reconoce_no_se_toca(self):
        with tempfile.TemporaryDirectory() as carpeta:
            png = Path(carpeta) / "a.png"
            png.write_bytes(self.PNG)
            jpeg = Path(carpeta) / "b.jpeg"
            jpeg.write_bytes(self.JPEG)
            rara = Path(carpeta) / "c.png"
            rara.write_bytes(b"GIF89a" + b"\x00" * 10)
            info = {"thumbnails": [
                {"filepath": str(png)},
                {"filepath": str(jpeg)},
                {"filepath": str(rara)},
                {"filepath": str(Path(carpeta) / "no-esta.png")},
                {"url": "https://x/sin-bajar.jpg"},
            ]}

            self.assertEqual(corregir_extensiones_miniaturas(info), [])
            self.assertTrue(png.is_file() and jpeg.is_file() and rara.is_file())

    def test_la_descarga_la_corrige_antes_de_convertir(self):
        info = {"thumbnails": []}
        corrector = _corrector_de_miniaturas()
        self.assertEqual(corrector.run(info), ([], info))


if __name__ == "__main__":
    unittest.main()
