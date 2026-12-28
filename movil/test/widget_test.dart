import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:descargador_movil/volumen_parejo.dart';
import 'package:descargador_movil/descargas_inteligentes.dart';
import 'package:descargador_movil/descubre.dart';
import 'package:descargador_movil/dj.dart';
import 'package:descargador_movil/pantalla_descubre.dart';
import 'package:descargador_movil/pantalla_inteligentes.dart';
import 'package:descargador_movil/hecho_para_ti.dart';
import 'package:descargador_movil/navegacion.dart';
import 'package:descargador_movil/pantalla_explorar.dart';
import 'package:descargador_movil/pantalla_mix.dart';
import 'package:descargador_movil/pantalla_pidele.dart';
import 'package:descargador_movil/secciones_inicio.dart';
import 'package:descargador_movil/ritmos.dart';
import 'package:descargador_movil/animaciones.dart';
import 'package:descargador_movil/salida_audio.dart';
import 'package:descargador_movil/posiciones.dart';
import 'package:descargador_movil/m3u.dart';
import 'package:descargador_movil/emisora.dart';
import 'package:descargador_movil/radio_mundial.dart';
import 'package:descargador_movil/traducir_letra.dart';
import 'package:descargador_movil/panel_letras.dart';
import 'package:descargador_movil/pantalla_radio.dart';
import 'package:descargador_movil/mini_reproductor.dart';
import 'package:descargador_movil/pantalla_lista.dart';
import 'package:descargador_movil/videoclip.dart';
import 'package:descargador_movil/suscripciones.dart';
import 'package:descargador_movil/mejor_calidad.dart';
import 'package:descargador_movil/copia_seguridad.dart';
import 'package:descargador_movil/autoeq.dart';
import 'package:descargador_movil/pantalla_ver.dart';
import 'package:descargador_movil/traduccion.dart';
import 'package:descargador_movil/pantalla_episodio.dart';
import 'package:descargador_movil/pantalla_anime.dart';
import 'package:descargador_movil/canales_oficiales.dart';
import 'package:descargador_movil/anime.dart';
import 'package:descargador_movil/atajos.dart';
import 'package:descargador_movil/main.dart';
import 'package:descargador_movil/busqueda.dart';
import 'package:descargador_movil/calidad.dart';
import 'package:descargador_movil/calidad_con_datos.dart';
import 'package:descargador_movil/catalogo.dart';
import 'package:descargador_movil/control_descarga.dart';
import 'package:descargador_movil/ecualizador.dart';
import 'package:descargador_movil/entrada.dart';
import 'package:descargador_movil/estado_reproductor.dart';
import 'package:descargador_movil/hoja_fundido.dart';
import 'package:descargador_movil/hoja_descarga.dart';
import 'package:descargador_movil/lista_secciones.dart';
import 'package:descargador_movil/listas.dart';
import 'package:descargador_movil/favoritas.dart';
import 'package:descargador_movil/fila_pista.dart';
import 'package:descargador_movil/formato.dart';
import 'package:descargador_movil/letras.dart';
import 'package:descargador_movil/nucleo.dart';
import 'package:descargador_movil/orden_aleatorio.dart';
import 'package:descargador_movil/dialogo_etiquetas.dart';
import 'package:descargador_movil/paleta.dart';
import 'package:descargador_movil/pantalla_artista.dart';
import 'package:descargador_movil/pantalla_biblioteca.dart';
import 'package:descargador_movil/pantalla_descarga.dart';
import 'package:descargador_movil/portadas.dart';
import 'package:descargador_movil/reproductor.dart';
import 'package:descargador_movil/tema.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'motor_falso.dart';

/// Respuestas del canal nativo. Las pruebas no arrancan Python ni tocan la red.
const MethodChannel _canal = MethodChannel('com.ruben.descargador/nucleo');

const String _busqueda = '{"ok":true,"resultados":['
    '{"titulo":"Cancion uno","autor":"Autor","duracion":254,"url":"https://www.youtube.com/watch?v=uno","miniatura":""},'
    '{"titulo":"Cancion dos","autor":"Otro","duracion":100,"url":"https://www.youtube.com/watch?v=dos","miniatura":""}]}';

void main() {
  // El almacenamiento del telefono tampoco existe en las pruebas.
  TestWidgetsFlutterBinding.ensureInitialized();
  // SQLite tampoco: se usa la version de escritorio, en memoria.
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  // Uno solo para todo el archivo: el reproductor tambien es unico.
  final MotorFalso motorFalso = MotorFalso();

  final List<MethodCall> llamadas = <MethodCall>[];
  // Lo que el telefono dice tener; alguna prueba necesita que no este vacio.
  String biblioteca = '{"ok":true,"elementos":[]}';
  /// Para dejar la lectura de la biblioteca a medias y colar algo por delante.
  Future<void>? frenoBiblioteca;
  /// Lo que otra app le comparte a esta al abrirla.
  String? compartida;
  String? atajo;
  /// Lo que responde cada fuente al buscar. Las que no esten, nada.
  ///
  /// Buscando en todas a la vez se pregunta a cada una: si todas devolvieran
  /// lo mismo, cada cancion saldria tres veces.
  Map<String, String> respuestas = <String, String>{};

  /// Lo que devuelve cada lista o canal, por su URL. Las que no esten, la de siempre.
  Map<String, String> listas = <String, String>{};

  /// Si la red de las pruebas es wifi (no cobra por datos).
  bool redSinLimite = true;

  /// Si el telefono de las pruebas esta enchufado.
  bool cargando = true;

  /// Lo que devuelve el selector de archivos al restaurar una copia.
  String? copiaElegida;
  String? importacion;
  /// Lo que responde la comprobacion de calidad, por enlace. Por defecto, lo
  /// que da YouTube de verdad: Opus a 127 kb/s.
  Map<String, String> calidades = <String, String>{};
  /// Lo que responde una descarga. null: que sale bien.
  String? respuestaDescarga;
  /// Lo mismo con las caratulas, que es donde espera la cancion que va a sonar.
  Future<void>? frenoCaratula;

  setUp(() async {
    motorFalso.reiniciar();
    JustAudioPlatform.instance = motorFalso;
    // Parado, como al abrir la app: si se quedara activo de la prueba
    // anterior, la siguiente carga no volveria a activarlo y el fallo del
    // ecualizador, que sale justo al activar, no se veria nunca.
    // Con limite: un motor que se quedo a medias no puede colgar todas las
    // pruebas que vienen detras.
    await EstadoReproductor.instancia.motor
        .stop()
        .timeout(const Duration(seconds: 3), onTimeout: () {});
    motorFalso.reiniciar();
    llamadas.clear();
    biblioteca = '{"ok":true,"elementos":[]}';
    frenoBiblioteca = null;
    compartida = null;
    atajo = null;
    Nucleo.enlaceCompartido.value = null;
    respuestas = <String, String>{'youtube': _busqueda};
    listas = <String, String>{};
    AniList.olvidar();
    AniList.transporte = (String _) async => _aniListFalso;
    // Sin ML Kit en las pruebas: por defecto falla, como sin red la primera vez.
    Traduccion.olvidar();
    Traduccion.motor = (String _) async => throw StateError('sin traductor');
    calidades = <String, String>{};
    respuestaDescarga = null;
    PantallaDescargaState.olvidarBusquedas();
    frenoCaratula = null;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // El reproductor y la descarga son unicos para toda la app: sin esto
    // una prueba heredaria lo que dejo la anterior.
    EstadoReproductor.instancia.reiniciar();
    ControlDescarga.instancia.reiniciar();
    Listas.instancia.reiniciar();
    Favoritas.instancia.reiniciar();
    VolumenParejo.instancia.reiniciar();
    Ritmos.instancia.reiniciar();
    Descubre.instancia.reiniciar();
    DescargasInteligentes.instancia.reiniciar();
    Letras.reiniciar();
    CalidadConDatos.instancia.reiniciar();
    // Sin animaciones sin fin: pumpAndSettle no acabaria nunca.
    Movimiento.bucles = false;
    tareasDeFondo = false;
    Suscripciones.instancia.reiniciar();
    AutoEq.olvidar();
    AutoEq.bajar = (Uri _) async => throw const ErrorAutoEq('sin red en las pruebas');
    redSinLimite = true;
    cargando = true;
    copiaElegida = null;
    importacion = null;
    Nucleo.olvidarCaratulas();
    Paleta.vaciar();
    await Catalogo.instancia.usarEnMemoria();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_canal, (MethodCall llamada) async {
      llamadas.add(llamada);
      if (llamada.method == 'biblioteca' && frenoBiblioteca != null) {
        await frenoBiblioteca;
      }
      if (llamada.method == 'caratula' && frenoCaratula != null) {
        await frenoCaratula;
      }
      return switch (llamada.method) {
        'urlCompartida' => compartida,
        'medirVolumen' => '{"ok":true,"lufs":-9.0}',
        'guardarCopia' => '{"ok":true,"ruta":"Descargas/Tumbao/tumbao-copia.json"}',
        'guardarLista' => '{"ok":true,"ruta":"Music/Tumbao/'
            '${(llamada.arguments as Map<dynamic, dynamic>)['nombre']}"}',
        'abrirCopia' => copiaElegida ?? '{"ok":false,"cancelado":true}',
        'importarMusica' => importacion ?? '{"ok":false,"cancelado":true}',
        'redSinLimite' => redSinLimite,
        'estaCargando' => cargando,
        'versionApp' => '2.0.0',
        'atajoPendiente' => () {
            final String? pendiente = atajo;
            atajo = null;
            return pendiente;
          }(),
        'biblioteca' => biblioteca,
        // «fuente|texto» para lo que cambia segun lo buscado; si no, por fuente.
        'buscar' => respuestas['${(llamada.arguments as Map<dynamic, dynamic>)['fuente']}|'
                '${(llamada.arguments as Map<dynamic, dynamic>)['texto']}'] ??
            respuestas[(llamada.arguments as Map<dynamic, dynamic>)['fuente']] ??
            '{"ok":true,"resultados":[]}',
        'calidad' => calidades[(llamada.arguments as Map<dynamic, dynamic>)['url']] ??
            '{"ok":true,"codec":"opus","kbps":127.0,"hz":48000,"sinPerdida":false}',
        'importarLista' => listas[(llamada.arguments as Map<dynamic, dynamic>)['url']] ??
            '{"ok":true,"titulo":"Mis temas","resultados":'
                '${_busqueda.substring(_busqueda.indexOf('['), _busqueda.length - 1)}}',
        'caratula' => '{"ok":true,"imagen":""}',
        'previsualizar' =>
          '{"ok":true,"url":"https://cdn/p","titulo":"Cancion uno","cabeceras":{}}',
        'eliminar' => '{"ok":true}',
        'avisarLote' => '{"ok":true}',
        'compartirArchivo' => '{"ok":true}',
        'compartirEnlace' => '{"ok":true}',
        'descargar' => respuestaDescarga ?? '{"ok":true,"archivos":["content://audio/99"]}',
        _ => '{"ok":true}',
      };
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_canal, null);
  });

  /// La pantalla del telefono de verdad (1080x2400), no la de 800x600 de
  /// las pruebas: en esa, lo que va debajo ni se llega a construir.
  void comoElTelefono(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
  }

  /// Abre la app y salta a Descargar, que ya no es la primera pestania.
  Future<void> abrir(WidgetTester tester) async {
    comoElTelefono(tester);
    await tester.pumpWidget(const AplicacionTumbao());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Descargar').last);
    await tester.pumpAndSettle();
  }

  /// Abre la app y se queda en Inicio.
  Future<void> abrirInicio(WidgetTester tester) async {
    comoElTelefono(tester);
    await tester.pumpWidget(const AplicacionTumbao());
    await tester.pumpAndSettle();
  }

  /// Abre la app y salta a Biblioteca.
  Future<void> abrirBiblioteca(WidgetTester tester) async {
    comoElTelefono(tester);
    await tester.pumpWidget(const AplicacionTumbao());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Biblioteca').last);
    await tester.pumpAndSettle();
  }

  testWidgets('arranca con un solo campo para buscar o pegar un enlace',
      (WidgetTester tester) async {
    await abrir(tester);

    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Busca o pega un enlace'), findsOneWidget);
    expect(find.text('Pegar'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'YouTube'), findsOneWidget);
    // Ya no hay dos modos entre los que cambiar.
    expect(find.byTooltip('Usar una URL'), findsNothing);
    // Musica o video se elige al descargar, con lo que se baja delante.
    expect(find.text('Musica'), findsNothing);
  });

  testWidgets('una busqueda pinta los resultados', (WidgetTester tester) async {
    await abrir(tester);

    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('Cancion uno'), findsOneWidget);
    expect(find.text('Cancion dos'), findsOneWidget);
    expect(llamadas.any((MethodCall c) => c.method == 'buscar'), isTrue);
  });

  testWidgets('tocar un resultado pregunta como bajarlo y lo baja asi',
      (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancion uno'));
    await tester.pumpAndSettle();

    // Lo que se va a bajar, delante, y las dos maneras.
    expect(find.text('¿Como lo quieres?'), findsOneWidget);
    expect(find.text('Cancion uno'), findsWidgets);
    expect(find.text('Musica'), findsOneWidget);
    expect(find.text('Video'), findsOneWidget);

    await tester.tap(find.text('Musica'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Descargar musica'));
    await tester.pump();
    // Antes de bajar se consulta el catalogo, que es una base de datos de
    // verdad: necesita tiempo real, no el reloj de mentira de la prueba.
    for (int i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    // El vigilante del progreso pregunta cada medio segundo hasta que acaba.
    await tester.pump(const Duration(seconds: 1));

    final MethodCall descarga = llamadas.lastWhere((MethodCall c) => c.method == 'descargar');
    expect((descarga.arguments as Map<dynamic, dynamic>)['soloAudio'], isTrue);
  });

  /// Busca, toca el primer resultado y lo baja como musica, esperando al final.
  Future<void> bajarElPrimero(WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancion uno'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Descargar musica'));
    await tester.pump();
    // El catalogo es una base de datos de verdad: necesita tiempo real.
    for (int i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('al acabar se dice como fue, aunque la lista este llena', (WidgetTester tester) async {
    // El fallo que arregla: el resultado solo se pintaba si no habia
    // resultados, y bajando de una busqueda siempre los hay.
    await bajarElPrimero(tester);

    expect(find.text('Cancion dos'), findsOneWidget, reason: 'la lista sigue ahi');
    expect(find.text('Guardado en tu biblioteca.'), findsOneWidget);
    expect(find.text('¿La escuchas ahora?'), findsOneWidget, reason: 'pregunta si ir a oirla');
  });

  testWidgets('un fallo al descargar tambien se ve, con su detalle', (WidgetTester tester) async {
    respuestaDescarga = '{"ok":false,"error":"No se pudo meter la portada.",'
        '"registro":["ERROR: Postprocessing: mutagen no esta"]}';
    await bajarElPrimero(tester);

    expect(find.text('No se pudo meter la portada.'), findsOneWidget);
    await tester.tap(find.text('Detalle'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ver detalle tecnico'));
    await tester.pumpAndSettle();
    expect(find.textContaining('mutagen no esta'), findsOneWidget);
  });

  testWidgets('con un origen sin perdida se puede pedir MP3 para ir rapido',
      (WidgetTester tester) async {
    respuestas['audius'] = '{"ok":true,"resultados":[{"titulo":"Cancion uno","autor":"Grupo",'
        '"duracion":180,"url":"https://audius.co/grupo/cancion-uno","miniatura":"",'
        '"calidad":{"codec":"wav","sinPerdida":true}}]}';
    respuestas.remove('youtube');
    comoElTelefono(tester);
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion uno');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancion uno'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Pesa mucho mas'), findsOneWidget);

    await tester.tap(find.text('Mejor MP3'));
    await tester.pumpAndSettle();

    expect(find.text('MP3 · 192 kb/s'), findsOneWidget);
    expect(find.textContaining('Pesa mucho mas'), findsNothing);
  });

  testWidgets('cerrar la hoja sin elegir no descarga nada', (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancion uno'));
    await tester.pumpAndSettle();

    // Tocar fuera de la hoja la cierra, como en cualquier app.
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();

    expect(find.text('¿Como lo quieres?'), findsNothing);
    expect(llamadas.any((MethodCall c) => c.method == 'descargar'), isFalse);
  });

  testWidgets('pegar un enlace de lista en el buscador ofrece traerla entera',
      (WidgetTester tester) async {
    // Regresion: antes habia que cambiar a modo URL primero, y pegarlo en el
    // buscador acababa en "Sin resultados".
    await abrir(tester);

    await tester.enterText(
      find.byType(TextField),
      'https://music.youtube.com/playlist?list=PLabc',
    );
    await tester.pumpAndSettle();
    // Antes de pulsar ya se dice que es y que va a pasar.
    expect(find.text('Lista de YouTube Music: veras sus pistas antes de bajarlas'),
        findsOneWidget);
    expect(find.text('Ver la lista'), findsOneWidget);

    await tester.tap(find.text('Ver la lista'));
    await tester.pumpAndSettle();
    expect(find.text('Cancion uno'), findsOneWidget);
  });





  testWidgets('pulsar sin escribir nada dice que hacer, debajo del campo',
      (WidgetTester tester) async {
    await abrir(tester);

    await tester.tap(find.widgetWithText(BotonDegradado, 'Buscar'));
    await tester.pumpAndSettle();

    expect(find.text('Escribe el nombre de una cancion o pega un enlace.'), findsOneWidget);
    expect(llamadas.any((MethodCall c) => c.method == 'buscar'), isFalse);
  });

  testWidgets('un enlace roto se avisa al pulsar y no arranca nada',
      (WidgetTester tester) async {
    const String aviso =
        'Ese enlace esta incompleto. Copialo otra vez desde la app donde lo viste.';
    await abrir(tester);

    await tester.enterText(find.byType(TextField), 'https//youtube.com/watch?v=abc');
    await tester.pumpAndSettle();
    // Mientras se escribe no se riñe: puede que aun no este terminado.
    expect(find.text(aviso), findsNothing);

    await tester.tap(find.widgetWithText(BotonDegradado, 'Descargar'));
    await tester.pumpAndSettle();
    expect(find.text(aviso), findsOneWidget);
    expect(find.text('¿Como lo quieres?'), findsNothing);
    expect(llamadas.any((MethodCall c) => c.method == 'descargar'), isFalse);

    // Y al volver a escribir se va.
    await tester.enterText(find.byType(TextField), 'https://youtu.be/abc');
    await tester.pumpAndSettle();
    expect(find.text(aviso), findsNothing);
  });

  testWidgets('un enlace dice de donde es, quita las fuentes y ofrece descargar',
      (WidgetTester tester) async {
    await abrir(tester);

    await tester.enterText(find.byType(TextField), 'Mira esto https://vm.tiktok.com/ZM123/ !');
    await tester.pumpAndSettle();

    expect(find.text('Enlace de TikTok: se descarga lo que abre'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'YouTube'), findsNothing);
    expect(find.widgetWithText(BotonDegradado, 'Descargar'), findsOneWidget);

    await tester.tap(find.widgetWithText(BotonDegradado, 'Descargar'));
    await tester.pumpAndSettle();
    expect(find.text('Enlace de TikTok'), findsOneWidget);
    expect(find.text('https://vm.tiktok.com/ZM123/'), findsOneWidget,
        reason: 'se baja el enlace, no la frase que lo acompanaba');
  });

  testWidgets('un video abierto desde una lista ofrece tambien la lista',
      (WidgetTester tester) async {
    await abrir(tester);

    await tester.enterText(
      find.byType(TextField),
      'https://www.youtube.com/watch?v=abc&list=PLxyz',
    );
    await tester.pumpAndSettle();

    // Lo que se estaba viendo es el video: eso es lo que baja el boton.
    expect(find.widgetWithText(BotonDegradado, 'Descargar'), findsOneWidget);
    await tester.tap(find.text('Ver la lista entera'));
    await tester.pumpAndSettle();

    final MethodCall pedida =
        llamadas.lastWhere((MethodCall c) => c.method == 'importarLista');
    expect((pedida.arguments as Map<dynamic, dynamic>)['url'],
        'https://www.youtube.com/playlist?list=PLxyz');
  });

  testWidgets('el boton Pegar trae lo copiado', (WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall llamada) async => llamada.method == 'Clipboard.getData'
          ? <String, dynamic>{'text': '  https://youtu.be/abc  '}
          : null,
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await abrir(tester);

    await tester.tap(find.text('Pegar'));
    await tester.pumpAndSettle();

    expect(find.text('https://youtu.be/abc'), findsOneWidget);
    expect(find.text('Enlace de YouTube: se descarga lo que abre'), findsOneWidget);
  });

  testWidgets('un enlace compartido abre directamente como bajarlo',
      (WidgetTester tester) async {
    compartida = 'https://www.instagram.com/reel/abc/';

    // Sin tocar la pestania: la app abre en Inicio y tiene que ir sola.
    await abrirInicio(tester);

    expect(find.text('¿Como lo quieres?'), findsOneWidget);
    expect(find.text('Enlace de Instagram'), findsOneWidget);
    final NavigationBar barra = tester.widget(find.byType(NavigationBar));
    expect(barra.selectedIndex, 1, reason: 'se queda en Descargar, donde se vera el progreso');
  });

  testWidgets('un nombre compartido se busca directamente', (WidgetTester tester) async {
    compartida = 'cancion';

    await abrirInicio(tester);

    expect(find.text('Cancion uno'), findsOneWidget);
    expect(llamadas.any((MethodCall c) => c.method == 'buscar'), isTrue);
  });

  testWidgets('una lista traida dice cuantas trae y ofrece bajarla entera',
      (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(
      find.byType(TextField),
      'https://music.youtube.com/playlist?list=PLabc',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ver la lista'));
    await tester.pumpAndSettle();

    expect(find.text('2 pistas · Mis temas'), findsOneWidget);
    expect(find.text('Descargar todo'), findsOneWidget);
  });

  testWidgets('bajar la lista entera pregunta como y dice cuantas son',
      (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(
      find.byType(TextField),
      'https://music.youtube.com/playlist?list=PLabc',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ver la lista'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Descargar todo'));
    await tester.pumpAndSettle();
    // La primera vez, musica: es una app para escuchar.
    expect(find.text('Descargar las 2 en musica'), findsOneWidget);

    await tester.tap(find.text('Video'));
    await tester.pumpAndSettle();
    expect(find.text('Descargar las 2 en video'), findsOneWidget);
  });

  testWidgets('los resultados de una busqueda no ofrecen descargar todo',
      (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('Cancion uno'), findsOneWidget);
    expect(find.textContaining('pistas ·'), findsNothing);
  });

  testWidgets('buscar con un enlace pegado no busca, lo resuelve',
      (WidgetTester tester) async {
    await abrir(tester);

    await tester.enterText(
      find.byType(TextField),
      'https://www.youtube.com/playlist?list=PLabc',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('Cancion uno'), findsOneWidget);
    expect(llamadas.any((MethodCall c) => c.method == 'importarLista'), isTrue);
    expect(llamadas.any((MethodCall c) => c.method == 'buscar'), isFalse);
  });

  testWidgets('el panel de opciones se abre y ofrece lo del nucleo',
      (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancion uno'));
    await tester.pumpAndSettle();

    // Las opciones de siempre, ahora desde donde se decide como bajarlo.
    await tester.tap(find.text('Video'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mas opciones'));
    await tester.pumpAndSettle();

    expect(find.text('Opciones'), findsOneWidget);
    expect(find.text('SUBTITULOS'), findsOneWidget);
    expect(find.text('Quitar patrocinios'), findsOneWidget);
  });

  testWidgets('la app abre en inicio y guia cuando no hay nada',
      (WidgetTester tester) async {
    await abrirInicio(tester);

    expect(find.text('Empieza tu biblioteca'), findsOneWidget);
    expect(find.text('Buscar musica'), findsOneWidget);
  });

  testWidgets('desde inicio se llega a descargar', (WidgetTester tester) async {
    await abrirInicio(tester);

    await tester.tap(find.text('Buscar musica'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Busca o pega un enlace'), findsOneWidget);
  });

  testWidgets('la biblioteca separa canciones, videos y listas',
      (WidgetTester tester) async {
    await abrir(tester);

    await tester.tap(find.text('Biblioteca'));
    await tester.pumpAndSettle();

    // Fichas y no pestanias con la cuenta: cuatro no cabian en un telefono.
    for (final String seccion in <String>['Canciones', 'Artistas', 'Videos', 'Listas']) {
      expect(find.widgetWithText(ChoiceChip, seccion), findsOneWidget);
    }
  });

  testWidgets('escuchar un resultado abre su vista previa',
      (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    // Un boton de escucha por resultado.
    expect(find.byIcon(Icons.play_circle_outline_rounded), findsNWidgets(2));

    await tester.tap(find.byIcon(Icons.play_circle_outline_rounded).first);
    // pumpAndSettle no sirve aqui: mientras prepara la pista hay un indicador
    // circular girando y nunca quedaria en reposo. Se bombea a mano lo
    // suficiente para que la navegacion asincrona termine.
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }

    // La vista previa se ve: titulo, autor y aviso de que no esta bajado.
    expect(find.text('VISTA PREVIA'), findsOneWidget);
    expect(find.text('Todavia no esta en tu telefono'), findsOneWidget);
    expect(find.textContaining('Descargar'), findsWidgets);
  });

  testWidgets('cancelar el dialogo de nueva lista no rompe nada',
      (WidgetTester tester) async {
    // Regresion: el controlador del campo se liberaba antes de que el dialogo
    // terminara de cerrarse y Flutter abortaba con _dependents.isEmpty.
    await abrir(tester);
    await tester.tap(find.text('Biblioteca'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Listas'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Listas'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nueva lista'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AlertDialog, 'Nueva lista'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.widgetWithText(AlertDialog, 'Nueva lista'), findsNothing);
  });

  testWidgets('no se puede crear una lista sin nombre', (WidgetTester tester) async {
    await abrir(tester);
    await tester.tap(find.text('Biblioteca'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Listas'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Listas'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nueva lista'));
    await tester.pumpAndSettle();

    final Finder crear = find.widgetWithText(FilledButton, 'Crear');
    expect(tester.widget<FilledButton>(crear).onPressed, isNull);

    await tester.enterText(find.byType(TextField).last, 'Para correr');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(crear).onPressed, isNotNull);
  });

  test('una lista recuerda sus pistas y las olvida al borrar la descarga',
      () async {
    final Listas listas = Listas.instancia;
    await listas.crear('Prueba');
    await listas.alternar('Prueba', 'content://audio/1');
    expect(listas.contiene('Prueba', 'content://audio/1'), isTrue);

    // Un nombre repetido no crea una segunda lista.
    expect(await listas.crear('Prueba'), isFalse);

    // Al eliminar el archivo debe desaparecer de todas las listas.
    await listas.olvidar('content://audio/1');
    expect(listas.contiene('Prueba', 'content://audio/1'), isFalse);
    await listas.borrar('Prueba');
    expect(listas.nombres, isNot(contains('Prueba')));
  });

  test('el catalogo reconoce la misma pista aunque cambie la URL', () async {
    final Catalogo catalogo = Catalogo.instancia;
    // La misma cancion llega distinta segun de donde se comparta.
    expect(Catalogo.identificador('https://www.youtube.com/watch?v=abc123'), 'abc123');
    expect(Catalogo.identificador('https://music.youtube.com/watch?v=abc123&list=X'), 'abc123');
    expect(Catalogo.identificador('https://youtu.be/abc123'), 'abc123');

    await catalogo.registrar(
      'https://www.youtube.com/watch?v=abc123',
      audio: true,
      uri: 'content://audio/7',
    );
    final String? hallado = await catalogo.buscar(
      'https://music.youtube.com/watch?v=abc123&list=X',
      audio: true,
    );
    expect(hallado, 'content://audio/7');
  });

  test('tener el MP3 no es tener el video', () async {
    final Catalogo catalogo = Catalogo.instancia;
    await catalogo.registrar('https://y/watch?v=zzz', audio: true, uri: 'content://audio/1');

    expect(await catalogo.buscar('https://y/watch?v=zzz', audio: true), 'content://audio/1');
    expect(await catalogo.buscar('https://y/watch?v=zzz', audio: false), isNull);
  });

  test('al borrar una descarga el catalogo la olvida', () async {
    final Catalogo catalogo = Catalogo.instancia;
    await catalogo.registrar('https://y/watch?v=kkk', audio: true, uri: 'content://audio/9');
    expect(await catalogo.cuantas(), 1);

    await catalogo.olvidar('content://audio/9');
    expect(await catalogo.cuantas(), 0);
    // Y vuelve a considerarse descargable.
    expect(await catalogo.buscar('https://y/watch?v=kkk', audio: true), isNull);
  });

  /// Estas van como pruebas normales y no con testWidgets: alli el reloj es
  /// simulado y las operaciones de SQLite, que corren en otro isolate, nunca
  /// llegarian a terminar.
  Future<void> bajarLote({required bool audio}) async {
    ControlDescarga.instancia.reiniciar();
    ControlDescarga.instancia.cambiarAjustes(Ajustes(url: '', soloAudio: audio));
    await ControlDescarga.instancia.iniciarVarios(
      <String>[
        'https://www.youtube.com/watch?v=uno',
        'https://www.youtube.com/watch?v=dos',
      ],
      nombreLista: 'Mis temas',
    );
  }

  test('el lote deja la lista creada con lo descargado', () async {
    await bajarLote(audio: false);

    expect(Listas.instancia.nombres, contains('Mis temas'));
    expect(Listas.instancia.contiene('Mis temas', 'content://audio/99'), isTrue);
  });

  test('en un lote ninguna pista avisa: hay un solo aviso al final', () async {
    await bajarLote(audio: true);

    final List<MethodCall> descargas =
        llamadas.where((MethodCall c) => c.method == 'descargar').toList();
    expect(descargas.length, 2);
    for (final MethodCall c in descargas) {
      expect((c.arguments as Map<dynamic, dynamic>)['avisar'], isFalse);
    }
    final List<MethodCall> avisos =
        llamadas.where((MethodCall c) => c.method == 'avisarLote').toList();
    expect(avisos.length, 1);
    expect((avisos.single.arguments as Map<dynamic, dynamic>)['cantidad'], 2);
  });

  test('lo ya descargado no se baja otra vez, solo entra en la lista', () async {
    await Catalogo.instancia.registrar(
      'https://www.youtube.com/watch?v=uno',
      audio: true,
      uri: 'content://audio/ya',
    );
    biblioteca = '{"ok":true,"elementos":[{"nombre":"Ya.mp3",'
        '"uri":"content://audio/ya","duracion":10,"tamano":1,"audio":true}]}';

    await bajarLote(audio: true);

    final List<MethodCall> descargas =
        llamadas.where((MethodCall c) => c.method == 'descargar').toList();
    expect(descargas.length, 1);
    expect((descargas.single.arguments as Map<dynamic, dynamic>)['url'],
        'https://www.youtube.com/watch?v=dos');

    // La lista queda completa igual: la que ya estaba y la nueva.
    expect(Listas.instancia.contiene('Mis temas', 'content://audio/ya'), isTrue);
    expect(Listas.instancia.contiene('Mis temas', 'content://audio/99'), isTrue);
  });

  test('si el archivo ya no esta en el telefono se vuelve a bajar', () async {
    // En el catalogo pero borrada por fuera: la biblioteca va vacia.
    await Catalogo.instancia.registrar(
      'https://www.youtube.com/watch?v=uno',
      audio: true,
      uri: 'content://audio/fantasma',
    );

    await bajarLote(audio: true);

    expect(llamadas.where((MethodCall c) => c.method == 'descargar').length, 2);
  });

  test('lo elegido para descargar se recuerda al volver a abrir la app', () async {
    final ControlDescarga control = ControlDescarga.instancia;
    control.cambiarAjustes(
      const Ajustes(url: '', calidad: 1080, fragmento: '1:00-2:00'),
    );
    await Future<void>.delayed(Duration.zero);

    // Como si se cerrara la app: vuelve a lo de fabrica y se recupera.
    control.reiniciar();
    expect(control.ajustes.soloAudio, isTrue, reason: 'de fabrica es musica');
    await control.recuperarAjustes();

    expect(control.ajustes.soloAudio, isFalse, reason: 'pero se eligio video');
    expect(control.ajustes.calidad, 1080);
    expect(control.ajustes.fragmento, isEmpty,
        reason: 'el trozo era para un video concreto, no para todos');
  });

  test('el trozo se usa en su descarga y despues se quita', () async {
    final ControlDescarga control = ControlDescarga.instancia;
    control.reiniciar();
    control.cambiarAjustes(const Ajustes(url: '', fragmento: '1:00-2:00'));

    await control.iniciar('https://y/1');

    final MethodCall descarga = llamadas.lastWhere((MethodCall c) => c.method == 'descargar');
    expect((descarga.arguments as Map<dynamic, dynamic>)['fragmento'], '1:00-2:00');
    expect(control.ajustes.fragmento, isEmpty,
        reason: 'si no, la siguiente descarga saldria recortada sin pedirlo');
  });

  test('una descarga suelta si avisa por si misma', () async {
    ControlDescarga.instancia.reiniciar();
    await ControlDescarga.instancia.iniciar('https://y/1');

    final MethodCall descarga =
        llamadas.lastWhere((MethodCall c) => c.method == 'descargar');
    expect((descarga.arguments as Map<dynamic, dynamic>)['avisar'], isTrue);
    expect(llamadas.any((MethodCall c) => c.method == 'avisarLote'), isFalse);
  });

  test('la repeticion cicla entre las tres opciones', () async {
    final EstadoReproductor estado = EstadoReproductor.instancia;
    expect(estado.repeticion, LoopMode.off);

    await estado.alternarRepeticion();
    expect(estado.repeticion, LoopMode.all);

    await estado.alternarRepeticion();
    expect(estado.repeticion, LoopMode.one);

    // Y vuelve al principio, para poder apagarla sin reiniciar la app.
    await estado.alternarRepeticion();
    expect(estado.repeticion, LoopMode.off);
  });

  test('sin cola no hay siguiente ni anterior', () {
    final EstadoReproductor estado = EstadoReproductor.instancia;
    expect(estado.cola, isEmpty);
    expect(estado.haySiguiente, isFalse);
    expect(estado.hayAnterior, isFalse);
  });

  test('los ajustes viajan al nucleo con los nombres que espera Kotlin', () {
    final Map<String, dynamic> mapa = const Ajustes(
      url: 'https://y/1',
      soloAudio: true,
      calidad: 720,
      bitrate: '320',
      subtitulos: 'es',
      fragmento: '00:10-00:20',
      sinPatrocinios: true,
    ).aMapa();

    expect(mapa['soloAudio'], isTrue);
    // En audio la altura no aplica: se manda 0 para que el nucleo la ignore.
    expect(mapa['calidad'], 0);
    expect(mapa['bitrate'], '320');
    expect(mapa['fragmento'], '00:10-00:20');
    expect(mapa['sinPatrocinios'], isTrue);
  });

  // --- Aleatorio, cola y temporizador ------------------------------------

  test('lo encolado a continuacion cae justo detras y no al azar', () {
    // Regresion: el orden de fabrica reparte las altas en un sitio cualquiera,
    // asi que "reproducir a continuacion" no reproducia a continuacion.
    // Se repite: con el reparto al azar acertar la posicion una vez es
    // cuestion de suerte, veinte seguidas no puede pasar.
    for (int intento = 0; intento < 20; intento++) {
      final OrdenAleatorio orden = OrdenAleatorio(azar: Random(intento));
      orden.insert(0, 5);
      orden.shuffle(initialIndex: 2);
      expect(orden.indices.first, 2, reason: 'lo que suena va en cabeza');

      orden.proximaInsercion = 1;
      orden.insert(5, 1);

      expect(orden.indices[1], 5);
      expect(orden.indices.length, 6);
    }
  });

  test('sin decir donde, lo encolado se reparte al azar', () {
    final OrdenAleatorio orden = OrdenAleatorio(azar: Random(7));
    orden.insert(0, 4);
    orden.insert(4, 1);

    // Cae donde sea, pero cae: ni se pierde ni se duplica.
    expect(orden.indices.toSet(), <int>{0, 1, 2, 3, 4});
  });

  test('al insertar en medio, la cola original se recoloca', () {
    final OrdenAleatorio orden = OrdenAleatorio();
    orden.insert(0, 3);
    orden.proximaInsercion = 0;
    orden.insert(1, 1);

    // La nueva ocupa la posicion 1, asi que las que estaban en 1 y 2 corren.
    expect(orden.indices.toSet(), <int>{0, 1, 2, 3});
    expect(orden.indices.first, 1);
  });

  test('al quitar pistas los indices se recolocan', () {
    final OrdenAleatorio orden = OrdenAleatorio();
    orden.insert(0, 5);
    orden.removeRange(1, 3);

    expect(orden.indices.toSet(), <int>{0, 1, 2});
  });

  test('el aleatorio se pone y se quita', () async {
    final EstadoReproductor estado = EstadoReproductor.instancia;
    expect(estado.aleatorio, isFalse);

    await estado.alternarAleatorio();
    expect(estado.aleatorio, isTrue);

    await estado.alternarAleatorio();
    expect(estado.aleatorio, isFalse);
  });

  test('el temporizador queda puesto y se puede quitar', () {
    final EstadoReproductor estado = EstadoReproductor.instancia;
    expect(estado.finSuenio, isNull);
    expect(estado.restanteSuenio, isNull);

    estado.dormirEn(const Duration(minutes: 30));
    expect(estado.finSuenio, isNotNull);
    expect(estado.restanteSuenio!.inMinutes, inInclusiveRange(29, 30));

    estado.cancelarSuenio();
    expect(estado.finSuenio, isNull);
  });

  test('cerrar el reproductor se lleva el temporizador por delante', () async {
    // Si no, la app se pausaria sola un rato despues de que ya no suene nada.
    final EstadoReproductor estado = EstadoReproductor.instancia;
    estado.dormirEn(const Duration(minutes: 15));

    await estado.cerrar();

    expect(estado.finSuenio, isNull);
  });

  // --- Buscar en la biblioteca -------------------------------------------

  test('la busqueda ignora tildes y mayusculas', () {
    expect(coincide('Corazon Partio', 'CORAZON'), isTrue);
    expect(coincide('Corazon Partio', 'partio'), isTrue);
    expect(coincide('Corazon Partio', 'bailando'), isFalse);
  });

  testWidgets('buscar en la biblioteca deja solo lo que casa',
      (WidgetTester tester) async {
    biblioteca = _conCanciones;
    await abrirBiblioteca(tester);
    expect(find.byType(FilaPista), findsNWidgets(3));

    await tester.enterText(find.byType(TextField), 'bailando');
    await tester.pumpAndSettle();

    expect(find.byType(FilaPista), findsOneWidget);
    expect(find.textContaining('Bailando'), findsWidgets);
  });

  testWidgets('importar musica propia la apunta con su calidad real y avisa', (WidgetTester tester) async {
    biblioteca = _conCanciones;
    importacion = '{"ok":true,"repetidos":1,"fallidos":0,"importados":[{"uri":"content://audio/77",'
        '"nombre":"Disco - Tema.flac","calidad":{"codec":"flac","kbps":null,"hz":96000,"bits":24}}]}';
    await abrirBiblioteca(tester);

    await tester.tap(find.byTooltip('Importar mi musica'));
    // La base de datos es de verdad (asincrona): se espera de verdad, y la rueda
    // de espera no deja que pumpAndSettle acabe hasta que termina.
    for (int i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('1 cancion importada · 1 ya estaba'), findsOneWidget);
    final CalidadAudio? calidad =
        await tester.runAsync<CalidadAudio?>(() => Catalogo.instancia.calidadDe('content://audio/77'));
    expect(calidad?.etiqueta, 'FLAC · 24 bits · 96 kHz');
    expect(llamadas.where((MethodCall l) => l.method == 'biblioteca').length, greaterThan(1),
        reason: 'la biblioteca se vuelve a leer para ensenar lo nuevo');
  });

  testWidgets('importar y echarse atras no dice nada', (WidgetTester tester) async {
    biblioteca = _conCanciones;
    await abrirBiblioteca(tester);

    await tester.tap(find.byTooltip('Importar mi musica'));
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(FilaPista), findsNWidgets(3));
  });

  testWidgets('una busqueda sin resultados lo dice', (WidgetTester tester) async {
    biblioteca = _conCanciones;
    await abrirBiblioteca(tester);

    await tester.enterText(find.byType(TextField), 'reggaeton');
    await tester.pumpAndSettle();

    expect(find.byType(FilaPista), findsNothing);
    expect(find.text('Nada con ese nombre.'), findsOneWidget);
  });

  testWidgets('ordenar alfabeticamente no se pierde con las tildes',
      (WidgetTester tester) async {
    biblioteca = _conCanciones;
    await abrirBiblioteca(tester);

    await tester.tap(find.byIcon(Icons.swap_vert_rounded));
    await tester.pumpAndSettle();
    // Se toca el elemento del menu y no su texto: el texto va desplazado
    // dentro de la fila y el toque caeria fuera.
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<Orden>, 'A - Z'));
    await tester.pumpAndSettle();

    final List<String> orden = tester
        .widgetList<FilaPista>(find.byType(FilaPista))
        .map((FilaPista f) => f.elemento.nombre)
        .toList();
    // "Amame" con tilde iria detras de la Z si se comparase en crudo.
    expect(orden.first, startsWith('Amame'));
    expect(orden.last, startsWith('Corazon'));
  });

  // --- Letras -------------------------------------------------------------

  test('la consulta se queda con el artista y el tema, sin el ruido', () {
    expect(
      Letras.consultaDe('Bad Bunny - Titi Me Pregunto (Video Oficial) | Un Verano [x1].mp3'),
      'Bad Bunny Titi Me Pregunto',
    );
    expect(
      Letras.consultaDe('Soda Stereo - De Musica Ligera (Official Video) [4K] [x2].mp3'),
      'Soda Stereo De Musica Ligera',
    );
  });

  test('un LRC se convierte en lineas con su instante', () {
    const String lrc = '[ar:Soda Stereo]\n'
        '[00:23.62] Ella durmio al calor de las masas\n'
        '[00:31.28] Y yo desperte queriendo sonarla\n'
        'sin marca, se ignora\n';

    final List<LineaLetra> lineas = Letras.analizarLrc(lrc);

    expect(lineas.length, 2);
    expect(lineas.first.desde, const Duration(seconds: 23, milliseconds: 620));
    expect(lineas.first.texto, 'Ella durmio al calor de las masas');
    expect(lineas.last.desde, const Duration(seconds: 31, milliseconds: 280));
  });

  test('una linea con varias marcas sale repetida en cada una', () {
    // Pasa con los estribillos: el LRC no repite el texto, repite el tiempo.
    final List<LineaLetra> lineas =
        Letras.analizarLrc('[00:10.00][01:20.50] El estribillo');

    expect(lineas.length, 2);
    expect(lineas.map((LineaLetra l) => l.texto).toSet(), <String>{'El estribillo'});
    expect(lineas.first.desde, const Duration(seconds: 10));
    expect(lineas.last.desde, const Duration(minutes: 1, seconds: 20, milliseconds: 500));
  });

  test('antes de la primera linea no se resalta ninguna', () {
    final Letra letra = Letra(
      lineas: Letras.analizarLrc('[00:23.00] Empieza aqui'),
      texto: '',
    );

    expect(letra.lineaEn(Duration.zero), -1);
    expect(letra.lineaEn(const Duration(seconds: 25)), 0);
  });

  test('entre versiones gana la que dura lo que nuestro archivo', () {
    // El mismo tema tiene version de album, remix y directo; la buena es la
    // que coincide en duracion con lo que tenemos bajado.
    final List<dynamic> candidatas = <dynamic>[
      <String, dynamic>{'duration': 180.0, 'syncedLyrics': '[00:01.00] corta'},
      <String, dynamic>{'duration': 291.0, 'syncedLyrics': '[00:01.00] la buena'},
      <String, dynamic>{'duration': 420.0, 'syncedLyrics': '[00:01.00] larga'},
    ];

    final Map<String, dynamic>? elegida = Letras.mejorCandidata(candidatas, 289);

    expect(elegida!['syncedLyrics'], contains('la buena'));
  });

  test('a igualdad de cercania se prefiere la sincronizada', () {
    final List<dynamic> candidatas = <dynamic>[
      <String, dynamic>{'duration': 200.0, 'plainLyrics': 'sin tiempos'},
      <String, dynamic>{'duration': 200.0, 'syncedLyrics': '[00:01.00] con tiempos'},
    ];

    final Map<String, dynamic>? elegida = Letras.mejorCandidata(candidatas, 200);

    expect(elegida!.containsKey('syncedLyrics'), isTrue);
  });

  test('una candidata sin letra no se elige', () {
    final List<dynamic> candidatas = <dynamic>[
      <String, dynamic>{'duration': 200.0, 'instrumental': true},
    ];

    expect(Letras.mejorCandidata(candidatas, 200), isNull);
  });

  test('la letra guardada vuelve tal cual, y "no habia" tambien se guarda', () async {
    final Catalogo catalogo = Catalogo.instancia;
    expect(await catalogo.letraDe('content://audio/1'), isNull);

    await catalogo.guardarLetra(
      'content://audio/1',
      lrc: '[00:05.00] Una linea',
      texto: 'Una linea',
    );
    expect((await catalogo.letraDe('content://audio/1'))!.lrc, contains('Una linea'));

    // Guardar vacio no es lo mismo que no haber buscado: sin distinguirlo se
    // repetiria la consulta fallida cada vez que se abre la cancion.
    await catalogo.guardarLetra('content://audio/2', lrc: '', texto: '');
    expect(await catalogo.letraDe('content://audio/2'), isNotNull);
  });

  test('un catalogo de la version vieja conserva lo descargado al actualizar',
      () async {
    // Lo mas delicado del cambio: en el telefono ya hay una base de la v1 con
    // las descargas dentro. Si la migracion estuviese mal, se perderian y todo
    // se volveria a bajar.
    final Directory temporal = await Directory.systemTemp.createTemp('tumbao');
    final String ruta = '${temporal.path}/catalogo.db';

    // Una base tal y como la dejo la version anterior: sin tabla de letras.
    final Database vieja = await openDatabase(
      ruta,
      version: 1,
      onCreate: (Database bd, int _) => bd.execute(
        'CREATE TABLE descargas (id TEXT NOT NULL, audio INTEGER NOT NULL, '
        'uri TEXT NOT NULL, fecha INTEGER NOT NULL, PRIMARY KEY (id, audio))',
      ),
    );
    await vieja.insert('descargas', <String, Object>{
      'id': 'abc123',
      'audio': 1,
      'uri': 'content://audio/7',
      'fecha': 0,
    });
    await vieja.close();

    final Database nueva = await Catalogo.abrirEn(ruta);
    try {
      // Salta cinco versiones de una vez, que es lo que le pasa a quien no
      // actualizo la app en un tiempo.
      expect(await nueva.getVersion(), Catalogo.version);
      final List<Map<String, Object?>> filas = await nueva.query('descargas');
      expect(filas.length, 1, reason: 'lo descargado no se toca');
      expect(filas.first['uri'], 'content://audio/7');
      // Y las tablas nuevas ya estan, listas para usarse.
      expect(await nueva.query('letras'), isEmpty);
      expect(await nueva.query('escuchas'), isEmpty);
      expect(await nueva.query('calidades'), isEmpty);
      expect(await nueva.query('favoritas'), isEmpty);
      expect(await nueva.query('volumenes'), isEmpty);
    } finally {
      await nueva.close();
      await temporal.delete(recursive: true);
    }
  });

  // --- Ecualizador y volumen ---------------------------------------------

  test('los ajustes del ecualizador van por frecuencia, valgan las bandas que valgan', () {
    // Cada telefono reparte sus bandas como quiere: lo que importa es la frecuencia.
    expect(Ajuste.graves.gananciaEn(60), greaterThan(Ajuste.graves.gananciaEn(8000)));
    expect(Ajuste.agudos.gananciaEn(14000), greaterThan(Ajuste.agudos.gananciaEn(60)));
    expect(Ajuste.voz.gananciaEn(1000), greaterThan(Ajuste.voz.gananciaEn(31)));
    expect(Ajuste.fiesta.gananciaEn(1000), lessThan(Ajuste.fiesta.gananciaEn(31)));
    for (final double hz in <double>[20, 60, 230, 910, 3600, 14000, 20000]) {
      expect(Ajuste.plano.gananciaEn(hz), 0);
    }
  });

  test('la curva se interpola en escala logaritmica, como oye el oido', () {
    const List<double> f = <double>[100, 1000];
    const List<double> g = <double>[0, 10];
    // 316 Hz esta a mitad de camino entre 100 y 1000 en escala logaritmica.
    expect(interpolarEnFrecuencia(f, g, 316.2), closeTo(5, 0.01));
    expect(interpolarEnFrecuencia(f, g, 20), 0, reason: 'por debajo, el extremo');
    expect(interpolarEnFrecuencia(f, g, 20000), 10);
  });

  test('hay quince ajustes y cada uno con su nombre', () {
    expect(Ajuste.todos, hasLength(16));
    expect(Ajuste.todos.map((Ajuste a) => a.nombre).toSet(), hasLength(16));
    expect(Ajuste.porNombre('Reggaeton'), Ajuste.reggaeton);
    expect(Ajuste.porNombre('No existe'), isNull);
  });

  test('la correccion de AutoEQ se lee y se reparte centrada en las bandas', () {
    final Correccion c = Correccion.desdeGraphicEq(
      'Audifonos de prueba',
      'GraphicEQ: 20 6.0; 100 6.0; 1000 0.0; 10000 -6.0; 20000 -6.0',
    );
    expect(c.frecuencias, hasLength(5));
    final List<double> bandas = c.paraBandas(<({double desde, double hasta})>[
      (desde: 30, hasta: 120),
      (desde: 120, hasta: 3000),
      (desde: 3000, hasta: 16000),
    ]);
    expect(bandas.first, greaterThan(bandas.last), reason: 'sube graves y baja agudos');
    expect(bandas.reduce((double a, double b) => a + b), closeTo(0, 0.001),
        reason: 'centrada: no baja el volumen de todo');
    expect(() => Correccion.desdeGraphicEq('x', 'esto no es una curva'), throwsFormatException);
    final Correccion vuelta = Correccion.desdeJson(c.aJson());
    expect(vuelta.nombre, 'Audifonos de prueba');
    expect(vuelta.ganancias, c.ganancias);
  });

  test('igualar el volumen no viaja con un formato que se copiaria', () {
    // El nucleo rechaza la descarga entera en ese caso, asi que se filtra aqui.
    for (final String formato in formatosSinNormalizar) {
      final Map<String, dynamic> mapa = Ajustes(
        url: 'https://y/1',
        soloAudio: true,
        normalizar: true,
        formatoAudio: formato,
      ).aMapa();
      expect(mapa['normalizar'], isFalse, reason: 'con $formato no se puede');
    }

    final Map<String, dynamic> mp3 = const Ajustes(
      url: 'https://y/1',
      soloAudio: true,
      normalizar: true,
      formatoAudio: 'mp3',
    ).aMapa();
    expect(mp3['normalizar'], isTrue);
  });

  group('discos', () {
    Elemento pista(String tema, {String album = '', int numero = 0}) => Elemento(
          nombre: 'Grupo - $tema [x$numero].opus',
          uri: 'content://audio/$tema',
          duracion: 180,
          tamano: 1,
          audio: true,
          carpeta: 'Music/Tumbao/',
          etiquetaAlbum: album,
          pista: numero,
        );

    test('el nombre de la carpeta no es un album', () {
      expect(pista('a', album: 'Tumbao').album, '');
      expect(pista('a', album: '<unknown>').album, '');
      expect(pista('a', album: 'Disco Entero').album, 'Disco Entero');
    });

    test('cada disco en el orden de sus pistas, y lo suelto al final', () {
      final List<({String album, List<Elemento> pistas})> grupos = Albumes.agrupar(<Elemento>[
        pista('Tercera', album: 'Disco', numero: 3),
        pista('Suelta'),
        pista('Primera', album: 'Disco', numero: 1),
        pista('Single', album: 'Solo una', numero: 1),
        pista('Segunda', album: 'Disco', numero: 2),
      ]);
      expect(grupos.map((({String album, List<Elemento> pistas}) g) => g.album), <String>['Disco', '']);
      expect(grupos.first.pistas.map((Elemento e) => e.tema), <String>['Primera', 'Segunda', 'Tercera']);
      // Un disco de una sola cancion es un single: va con lo suelto.
      expect(grupos.last.pistas.map((Elemento e) => e.tema), <String>['Suelta', 'Single']);
    });

    testWidgets('el artista ensenia sus discos y deja oirlos enteros', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: PantallaArtista(artista: 'Grupo', pistas: <Elemento>[
          pista('Dos', album: 'Disco Entero', numero: 2),
          pista('Uno', album: 'Disco Entero', numero: 1),
        ]),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Disco Entero'), findsOneWidget);
      expect(find.byTooltip('Oir el disco entero'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Uno')).dy, lessThan(tester.getTopLeft(find.text('Dos')).dy));
    });
  });

  group('letras de varias fuentes', () {
    const String uri = 'content://audio/1';
    const String lrc = '[00:10.00] Voy a reir\n[00:14.00] voy a bailar\n[00:18.00] vivir mi vida';
    final List<(String, Map<String, String>)> pedidas = <(String, Map<String, String>)>[];

    setUp(() {
      pedidas.clear();
      Letras.lrclib = (String ruta, Map<String, String> consulta) async {
        pedidas.add((ruta, consulta));
        return null;
      };
    });

    Future<Letra> buscar({String nombre = 'Marc Anthony - Vivir Mi Vida [v1].opus', bool deNuevo = false}) =>
        Letras.de(
          uri: uri,
          nombre: nombre,
          duracion: 251,
          artista: 'Marc Anthony',
          tema: 'Vivir Mi Vida',
          deNuevo: deNuevo,
        );

    test('si se bajo de YouTube, primero YouTube Music por su video', () async {
      await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=YXnjy5YlDwk', audio: true, uri: uri);
      final List<String> videos = <String>[];
      Letras.youtube = (String video) async {
        videos.add(video);
        return (lrc: lrc, texto: '', fuente: 'LyricFind', completa: true);
      };

      final Letra letra = await buscar();

      expect(videos, <String>['YXnjy5YlDwk']);
      expect(letra.lineas.map((LineaLetra l) => l.texto), <String>['Voy a reir', 'voy a bailar', 'vivir mi vida']);
      expect(pedidas, isEmpty, reason: 'con la sincronizada de YouTube no hace falta lrclib');
      expect((await Catalogo.instancia.letraDe(uri))!.lrc, contains('[00:14.00]voy a bailar'));
    });

    test('si YouTube solo la tiene de corrido, se busca una sincronizada en lrclib', () async {
      await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=YXnjy5YlDwk', audio: true, uri: uri);
      Letras.youtube = (String _) async => (lrc: '', texto: 'Voy a reir\nvoy a bailar', fuente: 'LyricFind', completa: true);
      Letras.lrclib = (String ruta, Map<String, String> consulta) async {
        pedidas.add((ruta, consulta));
        return ruta == '/api/get' ? <String, dynamic>{'syncedLyrics': lrc, 'plainLyrics': ''} : null;
      };

      final Letra letra = await buscar();

      expect(letra.sincronizada, isTrue);
      expect(pedidas.single.$2, <String, String>{
        'artist_name': 'Marc Anthony',
        'track_name': 'Vivir Mi Vida',
        'duration': '251',
      }, reason: 'por el artista y el titulo de la cancion, no por el nombre del archivo');
    });

    test('de corrido de YouTube si lrclib no tiene nada mejor', () async {
      await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=YXnjy5YlDwk', audio: true, uri: uri);
      Letras.youtube = (String _) async => (lrc: '', texto: 'Voy a reir', fuente: 'LyricFind', completa: true);
      final Letra letra = await buscar();
      expect(letra.sincronizada, isFalse);
      expect(letra.texto, 'Voy a reir');
    });

    test('al buscar no se acepta la letra de otro artista ni de otra version', () async {
      Letras.lrclib = (String ruta, Map<String, String> consulta) async {
        pedidas.add((ruta, consulta));
        if (ruta != '/api/search') return null;
        return <dynamic>[
          <String, dynamic>{'trackName': 'Vivir Mi Vida', 'artistName': 'Otro Cantante', 'duration': 251.0,
            'syncedLyrics': '[00:01.00] la de otro'},
          <String, dynamic>{'trackName': 'Vivir Mi Vida (En Vivo)', 'artistName': 'Marc Anthony', 'duration': 330.0,
            'syncedLyrics': '[00:01.00] el directo'},
          <String, dynamic>{'trackName': 'Vivir Mi Vida', 'artistName': 'Marc Anthony', 'duration': 252.0,
            'syncedLyrics': '[00:01.00] la buena'},
        ];
      };

      final Letra letra = await buscar();

      expect(letra.lineas.single.texto, 'la buena');
      expect(pedidas.last.$2['q'], 'Marc Anthony Vivir Mi Vida');
    });

    test('la de otra version da las palabras y guarda sus tiempos para cuadrarlos', () async {
      await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=YXnjy5YlDwk', audio: true, uri: uri);
      Letras.youtube = (String _) async => (lrc: '', texto: 'Voy a reir', fuente: 'LyricFind', completa: true);
      Letras.lrclib = (String ruta, Map<String, String> consulta) async => ruta != '/api/search'
          ? null
          : <dynamic>[
              <String, dynamic>{'trackName': 'Vivir Mi Vida', 'artistName': 'Marc Anthony', 'duration': 300.0,
                'syncedLyrics': '[00:01.00] voy a reir\n[00:05.00] voy a bailar'},
            ];
      final Letra letra = await buscar();
      expect(letra.sincronizada, isFalse, reason: 'sus tiempos irian a destiempo');
      expect(letra.porCuadrar, isTrue, reason: 'gana a la de corrido de YouTube: trae tiempos');
      expect(letra.otraVersion, const Duration(seconds: 49));
      expect(letra.texto, 'voy a reir\nvoy a bailar');
      expect(Letras.rangoDeCuadre(letra), const Duration(seconds: 57));

      expect((await Catalogo.instancia.letraDe(uri))!.lrc, startsWith('[length:05:00]\n'));
      final Letra guardada = await buscar();
      expect((guardada.porCuadrar, guardada.lineas.length), (true, 2), reason: 'al leerla sigue por cuadrar');

      final Letra hecha = await Letras.cuadrar(uri, guardada, const Duration(seconds: 21));
      expect((hecha.sincronizada, hecha.desfase), (true, const Duration(seconds: 21)));
      final Letra despues = await buscar();
      expect((despues.sincronizada, despues.desfase), (true, const Duration(seconds: 21)));
      expect((await Catalogo.instancia.letraDe(uri))!.lrc, isNot(contains('[length:')));
    });

    test('si la exacta es de corrido, se busca otra subida con tiempos', () async {
      Letras.lrclib = (String ruta, Map<String, String> consulta) async {
        pedidas.add((ruta, consulta));
        return ruta == '/api/get'
            ? <String, dynamic>{'plainLyrics': 'voy a reir\nvoy a bailar', 'syncedLyrics': null, 'duration': 251.0}
            : <dynamic>[
                <String, dynamic>{'trackName': 'Vivir Mi Vida', 'artistName': 'Marc Anthony', 'duration': 252.0,
                  'syncedLyrics': lrc},
              ];
      };
      final Letra letra = await buscar();
      expect(letra.sincronizada, isTrue, reason: 'antes se quedaba con la de corrido y no se movia');
      expect(pedidas.map(((String, Map<String, String>) p) => p.$1), <String>['/api/get', '/api/search']);
    });

    test('si lrclib responde 503, se reintenta', () async {
      int veces = 0;
      Letras.lrclib = (String ruta, Map<String, String> consulta) async {
        if (++veces < 3) throw const HttpException('lrclib respondio 503');
        return <String, dynamic>{'syncedLyrics': lrc};
      };
      expect((await buscar()).sincronizada, isTrue);
      expect(veces, 3);
    });

    test('si una fuente falla, la de corrido se ensenia pero no se guarda', () async {
      await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=YXnjy5YlDwk', audio: true, uri: uri);
      Letras.youtube = (String _) async => (lrc: '', texto: 'Voy a reir', fuente: 'LyricFind', completa: true);
      Letras.lrclib = (String ruta, Map<String, String> consulta) async =>
          throw const HttpException('lrclib respondio 503');
      final Letra caida = await buscar();
      expect(caida.texto, 'Voy a reir');
      expect(await Catalogo.instancia.letraDe(uri), isNull, reason: 'antes se quedaba de corrido para siempre');

      Letras.lrclib = (String ruta, Map<String, String> consulta) async =>
          ruta == '/api/get' ? <String, dynamic>{'syncedLyrics': lrc} : null;
      expect((await buscar()).sincronizada, isTrue, reason: 'la siguiente vez se vuelve a preguntar');
      expect((await Catalogo.instancia.letraDe(uri))!.lrc, isNotEmpty);
    });

    test('la plana de YouTube porque no respondio el cliente de los tiempos no se guarda', () async {
      await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=YXnjy5YlDwk', audio: true, uri: uri);
      Letras.youtube = (String _) async => (lrc: '', texto: 'Voy a reir', fuente: 'LyricFind', completa: false);
      Letras.lrclib = (String ruta, Map<String, String> consulta) async => null;
      expect((await buscar()).texto, 'Voy a reir');
      expect(await Catalogo.instancia.letraDe(uri), isNull);
    });

    test('buscar otra vez olvida lo guardado', () async {
      await Catalogo.instancia.guardarLetra(uri, lrc: '[00:01.00] la equivocada', texto: '');
      expect((await buscar()).lineas.single.texto, 'la equivocada');

      Letras.lrclib = (String ruta, Map<String, String> consulta) async =>
          ruta == '/api/get' ? <String, dynamic>{'syncedLyrics': lrc} : null;
      expect((await buscar(deNuevo: true)).lineas, hasLength(3));
    });

    test('una sola vez se olvidan las guardadas que nadie ajusto a mano', () async {
      await Catalogo.instancia.guardarLetra('content://audio/a', lrc: '[00:01.00] a', texto: '');
      await Catalogo.instancia.guardarLetra('content://audio/b', lrc: '[00:01.00] b', texto: '');
      await Catalogo.instancia.guardarDesfase('content://audio/b', 1500);

      await Letras.revisarGuardadas();
      expect(await Catalogo.instancia.letraDe('content://audio/a'), isNull);
      expect((await Catalogo.instancia.letraDe('content://audio/b'))!.desfase, 1500, reason: 'la ajustada se queda');

      await Catalogo.instancia.guardarLetra('content://audio/c', lrc: '[00:01.00] c', texto: '');
      await Letras.revisarGuardadas();
      expect(await Catalogo.instancia.letraDe('content://audio/c'), isNotNull, reason: 'solo la primera vez');
    });

    test('quien ya reviso, se le vuelven a buscar solo las de corrido', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{Letras.claveRevision: true});
      await Catalogo.instancia.guardarLetra('content://audio/a', lrc: '[00:01.00] a', texto: '');
      await Catalogo.instancia.guardarLetra('content://audio/b', lrc: '', texto: 'de corrido');

      await Letras.revisarGuardadas();
      expect(await Catalogo.instancia.letraDe('content://audio/a'), isNotNull);
      expect(await Catalogo.instancia.letraDe('content://audio/b'), isNull);

      await Catalogo.instancia.guardarLetra('content://audio/c', lrc: '', texto: 'otra');
      await Letras.revisarGuardadas();
      expect(await Catalogo.instancia.letraDe('content://audio/c'), isNotNull, reason: 'una sola vez');
    });

    testWidgets('la de otra version se cuadra con la voz buscando mas lejos y ya se mueve',
        (WidgetTester tester) async {
      const Elemento cancion = Elemento(
        nombre: 'Marc Anthony - Vivir Mi Vida [v1].opus', uri: uri, duracion: 251, tamano: 1, audio: true);
      final String versos = <String>[for (int i = 0; i < 8; i++) '[00:${(10 + 4 * i).toString().padLeft(2, '0')}.00] verso $i']
          .join('\n');
      await tester.runAsync(() => Catalogo.instancia.guardarLetra(uri, lrc: '[length:05:00]\n$versos', texto: ''));
      final List<MethodCall> pedidasVoz = <MethodCall>[];
      String respuesta = '{"ok":true,"desfase":0,"confianza":2.1,"ventaja":1.05,"seguro":false,"aplicar":false}';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_canal, (MethodCall llamada) async {
        if (llamada.method != 'sincronizarLetra') return '{"ok":true}';
        pedidasVoz.add(llamada);
        return respuesta;
      });
      Future<void> abrir() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
            MaterialApp(theme: Tema.construir(), home: const Scaffold(body: PanelLetras(elemento: cancion))));
        for (int i = 0; i < 6; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
          await tester.pump();
        }
      }

      await abrir();
      final Map<String, dynamic> pedido = jsonDecode(
          (pedidasVoz.single.arguments as Map<dynamic, dynamic>)['inicios'] as String) as Map<String, dynamic>;
      expect(pedido['rango'], 57000, reason: 'difieren 49 s, mas el margen de siempre');
      expect(find.text('Cuadrar con la voz'), findsOneWidget, reason: 'sin un ajuste claro sigue de corrido');
      expect(find.text('verso 3'), findsOneWidget);

      // A mano, y esta vez la voz si lo ve claro: aunque sea a 0 s, ya vale.
      respuesta = '{"ok":true,"desfase":19000,"confianza":6.0,"ventaja":1.8,"seguro":true,"aplicar":true}';
      await tester.tap(find.text('Cuadrar con la voz'));
      for (int i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump();
      }
      expect(find.textContaining('Letra cuadrada con la voz'), findsOneWidget);
      expect(find.text('+19.0 s'), findsOneWidget, reason: 'ya sincronizada, con su ajuste');
      expect(find.text('Cuadrar con la voz'), findsNothing);
      final ({String lrc, String texto, int desfase})? guardada =
          await tester.runAsync<({String lrc, String texto, int desfase})?>(() => Catalogo.instancia.letraDe(uri));
      expect((guardada!.desfase, guardada.lrc.contains('[length:')), (19000, false));
    });

    testWidgets('la voz cuadra la letra sola y tocar un verso salta con el ajuste', (WidgetTester tester) async {
      const Elemento cancion = Elemento(
        nombre: 'Marc Anthony - Vivir Mi Vida [v1].opus', uri: uri, duracion: 251, tamano: 1, audio: true);
      final String versos = <String>[for (int i = 0; i < 8; i++) '[00:${(10 + 4 * i).toString().padLeft(2, '0')}.00] verso $i']
          .join('\n');
      await tester.runAsync(() => Catalogo.instancia.guardarLetra(uri, lrc: versos, texto: ''));
      final List<MethodCall> pedidasVoz = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_canal, (MethodCall llamada) async {
        if (llamada.method != 'sincronizarLetra') return '{"ok":true}';
        pedidasVoz.add(llamada);
        return '{"ok":true,"desfase":1500,"confianza":5.2,"ventaja":1.9,"aplicar":true}';
      });

      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: const Scaffold(body: PanelLetras(elemento: cancion))));
      for (int i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump();
      }

      expect(jsonDecode((pedidasVoz.single.arguments as Map<dynamic, dynamic>)['inicios'] as String),
          <int>[for (int i = 0; i < 8; i++) 10000 + 4000 * i]);
      expect(find.text('+1.5 s'), findsOneWidget);
      expect(find.textContaining('Letra ajustada a la voz'), findsOneWidget);
      expect((await tester.runAsync(() => Catalogo.instancia.letraDe(uri)))!.desfase, 1500);

      // Tocar un verso salta a donde se canta, con el ajuste; y si la cancion
      // se cargo recortada por el fundido al compas, contando desde el corte.
      final Letra ajustada = Letra(lineas: Letras.analizarLrc(versos), texto: '', desfase: const Duration(milliseconds: 1500));
      expect(instanteDelVerso(ajustada, 2), const Duration(milliseconds: 19500));
      expect(instanteDelVerso(ajustada, 2, inicio: const Duration(milliseconds: 2400)), const Duration(milliseconds: 17100));
      expect(instanteDelVerso(ajustada.conDesfase(const Duration(seconds: -30)), 0), Duration.zero);

      // Ya intentada: al volver a abrirla no se repite.
      pedidasVoz.clear();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: const Scaffold(body: PanelLetras(elemento: cancion))));
      for (int i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump();
      }
      expect(pedidasVoz, isEmpty);
    });
  });

  group('letra traducida con la IA del telefono', () {
    const String lrc = '[00:01.00] I just called to say I love you\n'
        '[00:05.00] I just called to say how much I care\n'
        '[00:09.00]\n'
        '[00:12.00] I just called to say I love you, and I mean it';

    test('solo se ofrece cuando la letra parece en ingles', () {
      expect(TraducirLetra.pareceIngles(lrc), isTrue);
      expect(TraducirLetra.pareceIngles('Yo te quiero a ti, y tu me quieres a mi, que bonito es el amor contigo'), isFalse);
      expect(TraducirLetra.pareceIngles('oh yeah'), isFalse, reason: 'con tan poco no se sabe');
    });

    test('vuelve una traduccion por linea, en su orden', () async {
      Traduccion.motor = (String t) async => t.split('\n').map((String l) => l.isEmpty ? '' : 'ES:$l').join('\n');
      final Letra letra = Letra(lineas: Letras.analizarLrc(lrc), texto: '');
      final List<String>? t = await TraducirLetra.traducir(letra);
      expect(t, hasLength(letra.lineas.length));
      expect(t!.first, 'ES:I just called to say I love you');
      expect(t[2], '', reason: 'la linea vacia sigue vacia');
    });

    test('si el traductor descoloca las lineas, no se usa', () async {
      Traduccion.motor = (String t) async => 'Te llamo para decirte que te quiero';
      final Letra letra = Letra(lineas: Letras.analizarLrc(lrc), texto: '');
      expect(await TraducirLetra.traducir(letra), isNull);
    });

    testWidgets('el boton pone la traduccion debajo de cada verso', (WidgetTester tester) async {
      Traduccion.motor = (String t) async => t.split('\n').map((String l) => l.isEmpty ? '' : 'ES:$l').join('\n');
      const Elemento cancion = Elemento(
        nombre: 'Stevie Wonder - I Just Called [s1].opus',
        uri: 'content://audio/stevie',
        duracion: 200,
        tamano: 1,
        audio: true,
      );
      await tester.runAsync(() => Catalogo.instancia.guardarLetra(cancion.uri, lrc: lrc, texto: ''));
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: const Scaffold(body: PanelLetras(elemento: cancion)),
      ));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      expect(find.text('Traducir'), findsOneWidget);

      await tester.tap(find.text('Traducir'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      expect(find.text('ES:I just called to say I love you'), findsOneWidget);
      expect(find.text('Ver solo original'), findsOneWidget);
    });
  });

  group('radio en vivo', () {
    // Lo que devolvio Radio Browser de verdad, recortado.
    const String respuesta = '['
        '{"stationuuid":"a","name":"Radio Paradise Serenity - FLAC","codec":"FLAC","bitrate":0,'
        '"country":"The United States Of America","favicon":"https://img/rp.png",'
        '"url_resolved":"https://audio-geo.radioparadise.com/chan/42/x/4254/4/b/4254-0.flac"},'
        '{"stationuuid":"b","name":"Radio RPP Noticias","codec":"AAC","bitrate":128,"country":"Peru",'
        '"favicon":"","url_resolved":"https://mdstrm.com/audio/5fab3416b5f9ef165cfab6e9/icecast.audio"},'
        '{"stationuuid":"c","name":"RPP repetida","codec":"AAC","bitrate":128,"country":"Peru",'
        '"url_resolved":"https://mdstrm.com/audio/5fab3416b5f9ef165cfab6e9/icecast.audio"},'
        '{"stationuuid":"d","name":"Sin direccion","codec":"MP3","bitrate":128,"url_resolved":""}'
        ']';
    final List<Uri> pedidas = <Uri>[];

    setUp(() {
      pedidas.clear();
      RadioMundial.transporte = (Uri u) async {
        pedidas.add(u);
        return respuesta;
      };
      RadiosFavoritas.instancia.reiniciar();
    });

    test('sin direccion no hay emisora, y la repetida sale una vez', () {
      final List<EstacionRadio> e = RadioMundial.desdeRespuesta(respuesta);
      expect(e.map((EstacionRadio x) => x.nombre), <String>['Radio Paradise Serenity - FLAC', 'Radio RPP Noticias']);
      expect(e.first.sinPerdida, isTrue);
      expect(e.first.sello, 'FLAC · sin perdida');
      expect(e.last.sello, 'AAC 128 kb/s');
    });

    test('la busqueda pide lo elegido y oculta las caidas', () async {
      await RadioMundial.buscar(paisCodigo: 'PE', etiqueta: 'salsa', soloSinPerdida: true);
      final Map<String, String> q = pedidas.single.queryParameters;
      expect(q['countrycode'], 'PE');
      expect(q['tag'], 'salsa');
      expect(q['codec'], 'FLAC');
      expect(q['hidebroken'], 'true');
      expect(q['order'], 'votes');
    });

    test('las favoritas se guardan y vuelven', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final EstacionRadio rpp = RadioMundial.desdeRespuesta(respuesta).last;
      await RadiosFavoritas.instancia.alternar(rpp);
      RadiosFavoritas.instancia.reiniciar();
      await RadiosFavoritas.instancia.cargar();
      expect(RadiosFavoritas.instancia.todas.single.url, rpp.url);
      expect(CopiaSeguridad.preferencias, contains(RadiosFavoritas.clave));
    });

    testWidgets('tocar una emisora la pone en directo y la barra lo dice', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: const Scaffold(
          body: Column(children: <Widget>[Expanded(child: PantallaRadio()), MiniReproductor()]),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Radio RPP Noticias'), findsOneWidget);

      await tester.tap(find.text('Radio RPP Noticias'));
      await tester.pumpAndSettle();
      expect(EstadoReproductor.instancia.actual?.enVivo?.nombre, 'Radio RPP Noticias');
      expect(find.text('EN VIVO  ·  AAC 128 kb/s'), findsOneWidget);

      expect(find.byTooltip('Apagar la radio'), findsOneWidget);
      // El motor de audio trabaja con tiempo real: se apaga fuera del reloj
      // de mentira de la prueba.
      await tester.runAsync(() => EstadoReproductor.instancia.cerrar());
      await tester.pumpAndSettle();
      expect(find.textContaining('EN VIVO'), findsNothing);
    });

    test('apagar la radio no borra lo que se oia de la biblioteca', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        EstadoReproductor.claveSesion: '{"uris":["content://audio/1"],"indice":0,"posicion":1000}',
      });
      final EstadoReproductor estado = EstadoReproductor.instancia;
      await runZonedGuarded(() async {
        unawaited(estado.reproducirEmisora(RadioMundial.desdeRespuesta(respuesta).first));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await estado.cerrar();
      }, (Object _, StackTrace _) {});
      final SharedPreferences memoria = await SharedPreferences.getInstance();
      expect(memoria.getString(EstadoReproductor.claveSesion), isNotNull);
    });
  });

  group('radio de una cancion', () {
    Elemento cancion(String nombre, {bool audio = true}) => Elemento(
          nombre: '$nombre [${nombre.hashCode}].opus',
          uri: 'content://audio/${nombre.hashCode}',
          duracion: 200,
          tamano: 1,
          audio: audio,
        );
    final Elemento semilla = cancion('Bad Bunny - Titi Me Pregunto');
    final List<Elemento> biblioteca = <Elemento>[
      semilla,
      for (int i = 0; i < 40; i++) cancion('Otro $i - Tema $i'),
      cancion('Bad Bunny - Monaco'),
      cancion('bad bunny - Un Preview'),
      cancion('Bad Bunny - El videoclip', audio: false),
    ];

    test('empieza por la elegida y no pasa del largo', () {
      final List<Elemento> radio = Emisora.mezcla(semilla, biblioteca, azar: Random(1));
      expect(radio.first, semilla);
      expect(radio.length, Emisora.largo);
      expect(radio.where((Elemento e) => e.uri == semilla.uri).length, 1);
      expect(radio.any((Elemento e) => !e.audio), isFalse, reason: 'una radio es solo audio');
    });

    test('lo del mismo artista va delante, se escriba como se escriba', () {
      for (int vuelta = 0; vuelta < 20; vuelta++) {
        final List<Elemento> radio = Emisora.mezcla(semilla, biblioteca, azar: Random(vuelta));
        expect(radio.skip(1).take(2).map((Elemento e) => e.partes.artista.toLowerCase()),
            everyElement('bad bunny'));
      }
    });

    test('lo que gusta y lo que mas suena sube, y el azar cambia el orden', () {
      final Elemento querida = biblioteca[10];
      final Elemento oida = biblioteca[20];
      final List<Elemento> radio = Emisora.mezcla(semilla, biblioteca,
          favoritas: <String>{querida.uri}, escuchas: <String, int>{oida.uri: 50}, azar: Random(3));
      expect(radio.indexOf(querida), lessThan(12));
      expect(radio.indexOf(oida), lessThan(12));
      final List<Elemento> otra = Emisora.mezcla(semilla, biblioteca, azar: Random(4));
      expect(otra.skip(3).map((Elemento e) => e.uri), isNot(orderedEquals(radio.skip(3).map((Elemento e) => e.uri))));
    });
  });

  group('repetir un tramo', () {
    const Duration s10 = Duration(seconds: 10);
    const Duration s40 = Duration(seconds: 40);

    test('primero A, luego B, luego se quita', () {
      final ({Duration? a, Duration? b}) uno = EstadoReproductor.siguienteTramo(null, null, s10);
      expect((uno.a, uno.b), (s10, null));
      final ({Duration? a, Duration? b}) dos = EstadoReproductor.siguienteTramo(uno.a, uno.b, s40);
      expect((dos.a, dos.b), (s10, s40));
      final ({Duration? a, Duration? b}) tres = EstadoReproductor.siguienteTramo(dos.a, dos.b, s40);
      expect((tres.a, tres.b), (null, null));
    });

    test('marcar B antes que A les da la vuelta', () {
      final ({Duration? a, Duration? b}) t = EstadoReproductor.siguienteTramo(s40, null, s10);
      expect((t.a, t.b), (s10, s40));
    });

    test('un B pegado a A no hace un tramo', () {
      final ({Duration? a, Duration? b}) t =
          EstadoReproductor.siguienteTramo(s10, null, s10 + const Duration(milliseconds: 400));
      expect((t.a, t.b), (s10, null));
    });

    test('cambiar de cancion quita el tramo', () async {
      final EstadoReproductor estado = EstadoReproductor.instancia;
      await runZonedGuarded(() async {
        await estado.alternarTramo();
        expect(estado.puntoA, isNotNull);
        unawaited(estado.reproducirLista(_biblioteca3, 0));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await estado.cerrar();
      }, (Object _, StackTrace _) {});
      expect(estado.puntoA, isNull);
      expect(estado.puntoB, isNull);
    });
  });

  group('listas en .m3u', () {
    const Elemento tumbao = Elemento(
      nombre: 'Bad Bunny - Titi [a1].opus',
      uri: 'content://audio/1',
      duracion: 243.4,
      tamano: 1,
      audio: true,
      carpeta: 'Music/Tumbao/',
    );
    const Elemento vieja = Elemento(
      nombre: 'Tema viejo [a2].mp3',
      uri: 'content://audio/2',
      duracion: 180,
      tamano: 1,
      audio: true,
      carpeta: 'Music/Descargador/',
    );
    const Elemento video = Elemento(
      nombre: 'Clip [a3].mp4',
      uri: 'content://video/3',
      duracion: 200,
      tamano: 1,
      audio: false,
      carpeta: 'Movies/Tumbao/',
    );

    test('las rutas van desde la carpeta de la lista', () {
      expect(M3u.ruta(tumbao), 'Bad Bunny - Titi [a1].opus');
      expect(M3u.ruta(vieja), '../Descargador/Tema viejo [a2].mp3');
    });

    test('lleva duracion y artista - tema, y solo el audio', () {
      final String texto = M3u.texto(<Elemento>[tumbao, video, vieja]);
      expect(texto, startsWith('#EXTM3U\n'));
      expect(texto, contains('#EXTINF:243,Bad Bunny - Titi\nBad Bunny - Titi [a1].opus\n'));
      expect(texto, isNot(contains('Clip')));
      expect('\n'.allMatches(texto).length, 5);
    });

    test('el nombre no lleva lo que Android no acepta', () {
      expect(M3u.nombreArchivo('Rock/Pop: 2026'), 'Rock_Pop_ 2026.m3u');
      expect(M3u.nombreArchivo('  '), 'Lista.m3u');
    });

    testWidgets('el boton de la lista la guarda y lo dice', (WidgetTester tester) async {
      await Listas.instancia.cargar();
      await Listas.instancia.crear('Para el coche');
      await Listas.instancia.anadir('Para el coche', tumbao.uri);
      await tester.pumpWidget(MaterialApp(
        home: const PantallaLista(nombre: 'Para el coche', biblioteca: <Elemento>[tumbao]),
        theme: ThemeData.dark(),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Guardar como .m3u'));
      await tester.pumpAndSettle();

      final MethodCall guardada = llamadas.lastWhere((MethodCall c) => c.method == 'guardarLista');
      final Map<dynamic, dynamic> datos = guardada.arguments as Map<dynamic, dynamic>;
      expect(datos['nombre'], 'Para el coche.m3u');
      expect(datos['contenido'], contains('Bad Bunny - Titi [a1].opus'));
      expect(find.textContaining('Music/Tumbao/Para el coche.m3u'), findsOneWidget);
      await Listas.instancia.borrar('Para el coche');
    });
  });

  group('audios largos', () {
    Elemento de(double segundos) => Elemento(
          nombre: 'Mix [x].opus',
          uri: 'content://audio/mix',
          duracion: segundos,
          tamano: 10,
          audio: true,
        );

    test('solo un mix, un concierto o un podcast es largo', () {
      expect(EstadoReproductor.esLarga(de(3 * 60)), isFalse);
      expect(EstadoReproductor.esLarga(de(20 * 60)), isTrue);
      expect(EstadoReproductor.esLarga(de(90 * 60)), isTrue);
    });

    test('recuerdan por donde iban sin pisar a los videos', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      const Duration total = Duration(hours: 1);
      await Posiciones.audio.guardar('content://audio/mix', const Duration(minutes: 40), total);
      expect(await Posiciones.audio.de('content://audio/mix'), const Duration(minutes: 40));
      expect(await Posiciones.video.de('content://audio/mix'), isNull);

      // Acabado no se recuerda: la proxima vez empieza desde el principio.
      await Posiciones.audio.guardar('content://audio/mix', total - const Duration(seconds: 5), total);
      expect(await Posiciones.audio.de('content://audio/mix'), isNull);
    });

    test('la copia de seguridad se lleva tambien donde iban', () {
      for (final String clave in Posiciones.claves) {
        expect(CopiaSeguridad.preferencias, contains(clave));
      }
    });
  });

  test('partir por capitulos solo viaja en audio y sin trozo elegido', () {
    const Ajustes album = Ajustes(url: 'https://y/1', soloAudio: true, porCapitulos: true);
    expect(album.aMapa()['porCapitulos'], isTrue);
    expect(album.copiar(soloAudio: false).aMapa()['porCapitulos'], isFalse);
    expect(album.copiar(fragmento: '0:10-0:20').aMapa()['porCapitulos'], isFalse);
    expect(resumenDescarga(album), contains('una pista por capitulo'));
  });

  test('igualar el volumen no viaja al bajar video', () {
    final Map<String, dynamic> mapa = const Ajustes(
      url: 'https://y/1',
      normalizar: true,
    ).aMapa();

    expect(mapa['normalizar'], isFalse);
  });

  // --- Lo mas escuchado ---------------------------------------------------

  test('las escuchas se suman y salen de la mas oida a la menos', () async {
    final Catalogo catalogo = Catalogo.instancia;

    await catalogo.anotarEscucha('content://audio/1');
    await catalogo.anotarEscucha('content://audio/2');
    await catalogo.anotarEscucha('content://audio/2');
    await catalogo.anotarEscucha('content://audio/2');
    await catalogo.anotarEscucha('content://audio/3');
    await catalogo.anotarEscucha('content://audio/3');

    final List<({String uri, int veces})> ranking = await catalogo.masEscuchadas();

    expect(ranking.map((({String uri, int veces}) f) => f.uri).toList(),
        <String>['content://audio/2', 'content://audio/3', 'content://audio/1']);
    expect(ranking.first.veces, 3);
  });

  test('borrar una descarga se lleva sus escuchas y su letra', () async {
    // Si no, una pista borrada seguiria encabezando lo mas oido sin poder abrirse.
    final Catalogo catalogo = Catalogo.instancia;
    await catalogo.registrar('https://www.youtube.com/watch?v=abc',
        audio: true, uri: 'content://audio/9');
    await catalogo.anotarEscucha('content://audio/9');
    await catalogo.guardarLetra('content://audio/9', lrc: '[00:01.00] Algo', texto: 'Algo');

    await catalogo.olvidar('content://audio/9');

    expect(await catalogo.vecesEscuchada('content://audio/9'), 0);
    expect(await catalogo.letraDe('content://audio/9'), isNull);
    expect(await catalogo.buscar('https://www.youtube.com/watch?v=abc', audio: true), isNull);
  });

  test('pasar canciones de largo no las cuenta como escuchadas', () async {
    // El minimo existe para que buscar una cancion saltando veinte no deje a
    // las veinte como oidas.
    expect(EstadoReproductor.minimoParaContar, greaterThanOrEqualTo(
        const Duration(seconds: 15)));
  });

  test('el catalogo de la v5 gana los bits sin perder las calidades', () async {
    // La v5 guardaba la calidad sin los bits. Al pasar a la 6 se anaden, y lo
    // que ya estaba anotado tiene que seguir ahi.
    final Directory temporal = await Directory.systemTemp.createTemp('tumbao');
    final String ruta = '${temporal.path}/catalogo.db';
    final Database vieja = await openDatabase(
      ruta,
      version: 5,
      onCreate: (Database bd, int _) async {
        await bd.execute(
          'CREATE TABLE descargas (id TEXT NOT NULL, audio INTEGER NOT NULL, '
          'uri TEXT NOT NULL, fecha INTEGER NOT NULL, PRIMARY KEY (id, audio))',
        );
        await bd.execute(
          'CREATE TABLE letras (uri TEXT PRIMARY KEY, lrc TEXT NOT NULL, texto TEXT NOT NULL, '
          'fecha INTEGER NOT NULL, desfase INTEGER NOT NULL DEFAULT 0)',
        );
        await bd.execute(
          'CREATE TABLE escuchas (uri TEXT PRIMARY KEY, veces INTEGER NOT NULL, ultima INTEGER NOT NULL)',
        );
        await bd.execute(
          'CREATE TABLE calidades (uri TEXT PRIMARY KEY, codec TEXT NOT NULL, kbps REAL, '
          'hz INTEGER, fecha INTEGER NOT NULL)',
        );
      },
    );
    await vieja.insert('calidades', <String, Object>{
      'uri': 'content://audio/1', 'codec': 'opus', 'kbps': 127.0, 'hz': 48000, 'fecha': 0,
    });
    await vieja.close();

    final Database nueva = await Catalogo.abrirEn(ruta);
    try {
      expect(await nueva.getVersion(), Catalogo.version);
      final List<Map<String, Object?>> filas = await nueva.query('calidades');
      expect(filas.single['codec'], 'opus', reason: 'lo anotado no se pierde');
      expect(filas.single.containsKey('bits'), isTrue, reason: 'y la columna nueva ya esta');
    } finally {
      await nueva.close();
      await temporal.delete(recursive: true);
    }
  });

  test('el catalogo de la v2 tambien se actualiza sin perder nada', () async {
    final Directory temporal = await Directory.systemTemp.createTemp('tumbao');
    final String ruta = '${temporal.path}/catalogo.db';

    final Database vieja = await openDatabase(
      ruta,
      version: 2,
      onCreate: (Database bd, int _) async {
        await bd.execute(
          'CREATE TABLE descargas (id TEXT NOT NULL, audio INTEGER NOT NULL, '
          'uri TEXT NOT NULL, fecha INTEGER NOT NULL, PRIMARY KEY (id, audio))',
        );
        await bd.execute(
          'CREATE TABLE letras (uri TEXT PRIMARY KEY, lrc TEXT NOT NULL, '
          'texto TEXT NOT NULL, fecha INTEGER NOT NULL)',
        );
      },
    );
    await vieja.insert('descargas', <String, Object>{
      'id': 'xyz', 'audio': 1, 'uri': 'content://audio/5', 'fecha': 0,
    });
    await vieja.insert('letras', <String, Object>{
      'uri': 'content://audio/5', 'lrc': '[00:01.00] Hola', 'texto': 'Hola', 'fecha': 0,
    });
    await vieja.close();

    final Database nueva = await Catalogo.abrirEn(ruta);
    try {
      expect(await nueva.getVersion(), Catalogo.version);
      expect((await nueva.query('descargas')).length, 1, reason: 'lo descargado no se toca');
      // Las letras si se tiran, y a proposito: las guardadas antes se
      // eligieron sin comprobar que la cancion fuera la pedida, asi que
      // algunas eran de otro tema. Se vuelven a buscar bien.
      expect(await nueva.query('letras'), isEmpty);
      expect(await nueva.query('escuchas'), isEmpty);
    } finally {
      await nueva.close();
      await temporal.delete(recursive: true);
    }
  });

  // --- La letra tiene que ser la de esta cancion --------------------------

  test('el nombre se parte en artista y tema', () {
    expect(Letras.partesDe('Soda Stereo - De Musica Ligera [x1].mp3'),
        (artista: 'Soda Stereo', tema: 'De Musica Ligera'));
    expect(Letras.partesDe('KAROL G, Shakira - TQG (Official Video) [x2].mp3'),
        (artista: 'KAROL G, Shakira', tema: 'TQG'));
    // Sin guion no hay artista que sacar, y el tema es el nombre entero.
    expect(Letras.partesDe('Un tema suelto [x3].mp3'),
        (artista: '', tema: 'Un tema suelto'));
  });

  test('el parecido ignora tildes, mayusculas y puntuacion', () {
    expect(Letras.parecido('De Música Ligera', 'de musica ligera'), 1);
    // El servidor a veces repite el artista dentro del nombre del tema.
    expect(Letras.parecido('Soda Stereo - De Música Ligera', 'De Musica Ligera'), 1);
    expect(Letras.parecido('Adios Amor', 'Motor y Motivo'), 0);
  });

  test('no se acepta la letra de otra cancion aunque dure lo mismo', () {
    // Esto es lo que pasaba de verdad: buscando un tema de un grupo, el
    // servidor devuelve medio catalogo del grupo, y se colaba el que durase
    // parecido. Una letra equivocada es peor que ninguna.
    final List<dynamic> candidatas = <dynamic>[
      <String, dynamic>{
        'trackName': 'Adios Amor',
        'duration': 245.0,
        'syncedLyrics': '[00:01.00] linea',
      },
      <String, dynamic>{
        'trackName': 'Motor Y Motivo',
        'duration': 197.0,
        'syncedLyrics': '[00:01.00] linea',
      },
    ];

    final Map<String, dynamic>? elegida =
        Letras.mejorCandidata(candidatas, 245, tema: 'Motor y Motivo');

    expect(elegida!['trackName'], 'Motor Y Motivo');
    // Dura 48 s menos que nuestro archivo: es otra version. Las palabras valen,
    // pero sus tiempos no, asi que se ensenia de corrido.
    expect(Letras.otraVersion(elegida, 245), isTrue);
    expect(Letras.otraVersion(elegida, 200), isFalse);
  });

  test('si ninguna es la cancion pedida, se prefiere quedarse sin letra', () {
    final List<dynamic> candidatas = <dynamic>[
      <String, dynamic>{
        'trackName': 'Otra Cosa',
        'duration': 200.0,
        'syncedLyrics': '[00:01.00] linea',
      },
    ];

    expect(Letras.mejorCandidata(candidatas, 200, tema: 'Motor y Motivo'), isNull);
  });

  test('una candidata sin duracion no le gana a la que si encaja', () {
    // Antes puntuaba cero, que es la mejor nota posible, y salia elegida
    // siempre por no poder compararla.
    final List<dynamic> candidatas = <dynamic>[
      <String, dynamic>{'trackName': 'El Tema', 'syncedLyrics': '[00:01.00] sin duracion'},
      <String, dynamic>{
        'trackName': 'El Tema',
        'duration': 200.0,
        'syncedLyrics': '[00:01.00] con duracion',
      },
    ];

    final Map<String, dynamic>? elegida =
        Letras.mejorCandidata(candidatas, 200, tema: 'El Tema');

    expect(elegida!['duration'], 200.0);
  });

  test('el desfase corre la letra entera', () {
    final Letra letra = Letra(
      lineas: Letras.analizarLrc('[00:10.00] una\n[00:20.00] otra'),
      texto: '',
    );
    expect(letra.lineaEn(const Duration(seconds: 12)), 0);
    expect(letra.lineaEn(const Duration(seconds: 22)), 1);

    // Con cinco segundos de retraso, a los 12 aun no ha entrado la primera.
    final Letra retrasada = letra.conDesfase(const Duration(seconds: 5));
    expect(retrasada.lineaEn(const Duration(seconds: 12)), -1);
    expect(retrasada.lineaEn(const Duration(seconds: 16)), 0);

    // Y adelantandola, entra antes.
    final Letra adelantada = letra.conDesfase(const Duration(seconds: -5));
    expect(adelantada.lineaEn(const Duration(seconds: 6)), 0);
  });

  test('el ajuste de sincronia se guarda y vuelve con la letra', () async {
    final Catalogo catalogo = Catalogo.instancia;
    await catalogo.guardarLetra('content://audio/4', lrc: '[00:01.00] algo', texto: 'algo');
    expect((await catalogo.letraDe('content://audio/4'))!.desfase, 0);

    await catalogo.guardarDesfase('content://audio/4', 1500);

    expect((await catalogo.letraDe('content://audio/4'))!.desfase, 1500);
  });

  // --- El video vertical tiene que caber -----------------------------------

  /// Un movil en vertical, que es donde se vio el fallo.
  Future<void> enPantallaDeMovil(WidgetTester tester, Widget hijo) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: hijo)));
  }

  testWidgets('un video vertical no empuja los controles fuera de la pantalla',
      (WidgetTester tester) async {
    await enPantallaDeMovil(
      tester,
      const MarcoVideo(
        // 9:16, un reel. Con la altura libre se estiraba a 1,78 veces el ancho.
        proporcion: 9 / 16,
        video: ColoredBox(color: Colors.black),
        controles: SizedBox(height: 200, key: ValueKey<String>('controles')),
      ),
    );

    expect(tester.takeException(), isNull);
    // Y los controles se ven enteros, no solo "sin excepcion".
    final double abajo = tester.getBottomLeft(find.byKey(const ValueKey<String>('controles'))).dy;
    expect(abajo, lessThanOrEqualTo(tester.view.physicalSize.height / tester.view.devicePixelRatio));
  });

  testWidgets('el hueco libre era lo que desbordaba', (WidgetTester tester) async {
    // Demuestra la causa: el mismo contenido con Spacer, como estaba antes.
    await enPantallaDeMovil(
      tester,
      const Column(
        children: <Widget>[
          Spacer(),
          AspectRatio(aspectRatio: 9 / 16, child: ColoredBox(color: Colors.black)),
          Spacer(),
          SizedBox(height: 200),
        ],
      ),
    );

    expect(tester.takeException(), isNotNull);
  });

  testWidgets('un video apaisado se sigue viendo igual', (WidgetTester tester) async {
    await enPantallaDeMovil(
      tester,
      const MarcoVideo(
        proporcion: 16 / 9,
        video: ColoredBox(color: Colors.black, key: ValueKey<String>('video')),
        controles: SizedBox(height: 200),
      ),
    );

    expect(tester.takeException(), isNull);
    final Size medida = tester.getSize(find.byKey(const ValueKey<String>('video')));
    // Cabe de sobra, asi que manda el ancho y conserva su proporcion.
    expect(medida.width / medida.height, closeTo(16 / 9, 0.01));
  });

  testWidgets('un video que aun no se ha medido no rompe nada',
      (WidgetTester tester) async {
    await enPantallaDeMovil(
      tester,
      const MarcoVideo(
        proporcion: 0,
        video: ColoredBox(color: Colors.black),
        controles: SizedBox(height: 200),
      ),
    );

    expect(tester.takeException(), isNull);
  });

  // --- Que abrir la app no cueste una vida --------------------------------

  int peticionesDePortada() =>
      llamadas.where((MethodCall c) => c.method == 'caratula').length;

  testWidgets('una portada no se vuelve a pedir en cada reconstruccion',
      (WidgetTester tester) async {
    // Regresion: la peticion salia dentro de build(), asi que cada
    // reconstruccion cruzaba a Kotlin, leia MediaStore y recomprimia el JPEG.
    const Elemento pista = Elemento(
      nombre: 'Una [x].mp3',
      uri: 'content://audio/1',
      duracion: 100,
      tamano: 10,
      audio: true,
    );

    await tester.pumpWidget(const MaterialApp(home: PortadaLocal(elemento: pista)));
    await tester.pumpAndSettle();
    expect(peticionesDePortada(), 1);

    // Se reconstruye desde cero y ya no hace falta volver a pedirla.
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: PortadaLocal(elemento: pista, lado: 120)),
    ));
    await tester.pumpAndSettle();
    expect(peticionesDePortada(), 1);
  });

  testWidgets('varias filas de la misma pista comparten una sola peticion',
      (WidgetTester tester) async {
    const Elemento pista = Elemento(
      nombre: 'Una [x].mp3',
      uri: 'content://audio/1',
      duracion: 100,
      tamano: 10,
      audio: true,
    );

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Column(
          children: <Widget>[
            PortadaLocal(elemento: pista),
            PortadaLocal(elemento: pista),
            PortadaLocal(elemento: pista),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(peticionesDePortada(), 1);
  });

  testWidgets('al arrancar no se prepara la biblioteca entera',
      (WidgetTester tester) async {
    // El IndexedStack construia las tres pestanias a la vez y cada una pedia
    // las portadas de lo suyo antes de que se viera nada.
    biblioteca = _conCanciones;
    await abrirInicio(tester);

    expect(find.byType(FilaPista), findsNothing,
        reason: 'la biblioteca no se construye hasta que se abre');
    // Inicio ensenia la misma pista en «continuar» y en el carrusel, pero solo
    // se pide una portada por cancion distinta.
    expect(peticionesDePortada(), 3);

    await tester.tap(find.text('Biblioteca').last);
    await tester.pumpAndSettle();

    expect(find.byType(FilaPista), findsWidgets);
    // Y al abrirla no se vuelve a pedir ninguna: ya estaban guardadas.
    expect(peticionesDePortada(), 3);
  });

  testWidgets('borrar una descarga olvida su portada', (WidgetTester tester) async {
    const Elemento pista = Elemento(
      nombre: 'Una [x].mp3',
      uri: 'content://audio/1',
      duracion: 100,
      tamano: 10,
      audio: true,
    );
    await tester.pumpWidget(const MaterialApp(home: PortadaLocal(elemento: pista)));
    await tester.pumpAndSettle();
    expect(Nucleo.caratulaConocida(pista.uri), isTrue);

    Nucleo.olvidarCaratula(pista.uri);

    expect(Nucleo.caratulaConocida(pista.uri), isFalse);
  });

  // --- Retomar donde se dejo ----------------------------------------------

  Elemento pistaDe(String nombre, String uri) => Elemento(
        nombre: nombre,
        uri: uri,
        duracion: 100,
        tamano: 10,
        audio: true,
      );

  test('al volver a abrir se retoma la cola donde estaba', () {
    final String guardado = jsonEncode(<String, dynamic>{
      'uris': <String>['content://audio/1', 'content://audio/2', 'content://audio/3'],
      'indice': 1,
      'posicion': 42000,
    });

    final ({List<Elemento> cola, int indice, Duration posicion})? sesion =
        EstadoReproductor.sesionDesde(guardado, _biblioteca3);

    expect(sesion!.cola.map((Elemento e) => e.uri).toList(),
        <String>['content://audio/1', 'content://audio/2', 'content://audio/3']);
    expect(sesion.indice, 1, reason: 'se queda en la que sonaba, no en la primera');
    expect(sesion.posicion, const Duration(seconds: 42));
  });

  test('lo que ya se borro se cae de la cola al retomarla', () {
    // La sesion guardo tres, pero la primera ya no esta en el telefono. El
    // sitio se busca por la cancion, no por el numero que tenia.
    final String guardado = jsonEncode(<String, dynamic>{
      'uris': <String>['content://audio/9', 'content://audio/1', 'content://audio/2'],
      'indice': 2,
      'posicion': 0,
    });

    final ({List<Elemento> cola, int indice, Duration posicion})? sesion =
        EstadoReproductor.sesionDesde(guardado, _biblioteca3);

    expect(sesion!.cola.length, 2, reason: 'la que ya no existe no se encola');
    expect(sesion.cola[sesion.indice].uri, 'content://audio/2');
  });

  test('si no queda nada de la sesion, no se retoma', () {
    final String guardado = jsonEncode(<String, dynamic>{
      'uris': <String>['content://audio/borrada'],
      'indice': 0,
      'posicion': 0,
    });

    expect(EstadoReproductor.sesionDesde(guardado, _biblioteca3), isNull);
  });

  test('una sesion ilegible no impide abrir la app', () {
    for (final String basura in <String>['esto no es json', '[]', '{}', '{"uris":[]}']) {
      expect(EstadoReproductor.sesionDesde(basura, _biblioteca3), isNull,
          reason: 'con $basura');
    }
  });

  test('sin sesion guardada no se inventa ninguna cola', () async {
    biblioteca = _conCanciones;
    final EstadoReproductor estado = EstadoReproductor.instancia;

    await estado.restaurarSesion();

    expect(estado.cola, isEmpty);
    expect(estado.actual, isNull);
  });

  test('lo que pida el usuario manda sobre la sesion que se esta retomando', () async {
    // El fallo que arregla: retomar la sesion tarda -leer la biblioteca y una
    // caratula por pista- y al terminar cargaba su cola a lo bruto. Si en esa
    // espera el usuario tocaba una cancion, se la quitaba de debajo: la
    // pantalla seguia mostrando la suya, el motor se quedaba con la vieja y
    // parada, y el telefono anunciaba otra cancion distinta.
    SharedPreferences.setMockInitialValues(<String, Object>{
      EstadoReproductor.claveSesion: jsonEncode(<String, dynamic>{
        'uris': <String>['content://audio/1', 'content://audio/2'],
        'indice': 0,
        'posicion': 42000,
      }),
    });
    biblioteca = _conCanciones;
    final EstadoReproductor estado = EstadoReproductor.instancia;

    // El freno deja el retomado parado leyendo la biblioteca, que es donde
    // estaba cuando el usuario toco la pantalla.
    final Completer<void> puerta = Completer<void>();
    frenoBiblioteca = puerta.future;

    final Future<void> retomando = estado.restaurarSesion();
    await Future<void>.delayed(Duration.zero);
    await estado.cerrar();
    puerta.complete();
    await runZonedGuarded(() => retomando, (Object _, StackTrace _) {});

    expect(estado.cola, isEmpty, reason: 'lo retomado llego tarde y no manda');
    expect(estado.actual, isNull);
  });

  test('sin nadie tocando nada, la sesion si se retoma', () async {
    // La otra cara: el corte solo puede saltar cuando el usuario ha pedido
    // algo, no siempre.
    SharedPreferences.setMockInitialValues(<String, Object>{
      EstadoReproductor.claveSesion: jsonEncode(<String, dynamic>{
        'uris': <String>['content://audio/1', 'content://audio/2'],
        'indice': 1,
        'posicion': 0,
      }),
    });
    biblioteca = _conCanciones;
    final EstadoReproductor estado = EstadoReproductor.instancia;

    await estado.restaurarSesion();

    expect(estado.cola.map((Elemento e) => e.uri).toList(),
        <String>['content://audio/1', 'content://audio/2']);
    expect(estado.actual?.elemento?.uri, 'content://audio/2',
        reason: 'se queda en la que sonaba, no en la primera');
    expect(estado.motor.audioSources.length, 2, reason: 'y el motor la tiene de verdad');
  });

  test('guardar sin cola no borra la sesion que hay que retomar', () async {
    // El fallo que arregla: el motor avisa de su posicion nada mas crearse,
    // con la cola aun vacia, y guardar en ese momento borraba lo guardado. Si
    // ese aviso llegaba antes que el retomado, la sesion se perdia al abrir.
    final String guardada = jsonEncode(<String, dynamic>{
      'uris': <String>['content://audio/1'],
      'indice': 0,
      'posicion': 0,
    });
    SharedPreferences.setMockInitialValues(<String, Object>{
      EstadoReproductor.claveSesion: guardada,
    });

    await EstadoReproductor.instancia.guardarSesion();

    final SharedPreferences memoria = await SharedPreferences.getInstance();
    expect(memoria.getString(EstadoReproductor.claveSesion), guardada);
  });

  test('cerrar si olvida la sesion', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      EstadoReproductor.claveSesion: '{"uris":["content://audio/1"],"indice":0,"posicion":0}',
    });

    await EstadoReproductor.instancia.cerrar();
    // cerrar no espera a borrarla; se deja terminar.
    await Future<void>.delayed(Duration.zero);

    final SharedPreferences memoria = await SharedPreferences.getInstance();
    expect(memoria.getString(EstadoReproductor.claveSesion), isNull,
        reason: 'quien cierra el reproductor no quiere que vuelva al abrir');
  });

  test('retomar la sesion deja de pedir caratulas en cuanto el usuario toca algo', () async {
    // El fallo que arregla: al abrir, retomar pide una caratula por cancion,
    // de ocho en ocho y por el mismo canal que usa todo lo demas. Si el
    // usuario tocaba una cancion a mitad, retomar seguia hasta la ultima y lo
    // suyo esperaba detras. Con una biblioteca grande era una espera larga.
    final List<String> uris = <String>[
      for (int i = 0; i < 40; i++) 'content://audio/$i',
    ];
    biblioteca = jsonEncode(<String, dynamic>{
      'ok': true,
      'elementos': <Map<String, dynamic>>[
        for (final String u in uris)
          <String, dynamic>{
            'nombre': 'Tema ${u.split('/').last} [x].mp3',
            'tamano': 100,
            'duracion': 100,
            'audio': true,
            'uri': u,
          },
      ],
    });
    SharedPreferences.setMockInitialValues(<String, Object>{
      EstadoReproductor.claveSesion:
          jsonEncode(<String, dynamic>{'uris': uris, 'indice': 0, 'posicion': 0}),
    });
    final EstadoReproductor estado = EstadoReproductor.instancia;
    final Completer<void> puerta = Completer<void>();
    frenoCaratula = puerta.future;

    await runZonedGuarded(() async {
      final Future<void> retomando = estado.restaurarSesion();
      // Deja que llegue a la primera tanda y se quede esperandola.
      while (!llamadas.any((MethodCall l) => l.method == 'caratula')) {
        await Future<void>.delayed(Duration.zero);
      }
      await estado.cerrar();
      puerta.complete();
      await retomando;
    }, (Object _, StackTrace _) {});

    final int pedidas = llamadas.where((MethodCall l) => l.method == 'caratula').length;
    expect(pedidas, lessThanOrEqualTo(8),
        reason: 'la primera tanda ya estaba en camino; las otras cuatro sobraban');
  });

  test('una carga que el usuario deja atras no se anuncia como error', () async {
    // El fallo que arregla: poner una cola larga espera a tener una caratula
    // por cancion. Si en esa espera el usuario pedia otra cosa, el motor
    // abandonaba la primera con un «Loading interrupted» y la pantalla lo
    // sacaba como si algo se hubiera roto, justo encima de la que si iba a
    // sonar.
    biblioteca = _conCanciones;
    final EstadoReproductor estado = EstadoReproductor.instancia;
    final Completer<void> puerta = Completer<void>();
    frenoCaratula = puerta.future;

    // Todo dentro de la zona: en el escritorio no hay motor de audio y lo que
    // protesta por lo bajo no es lo que se esta mirando aqui.
    await runZonedGuarded(() async {
      final Future<void> poniendo = estado.reproducirLista(_biblioteca3, 0);
      await Future<void>.delayed(Duration.zero);
      await estado.cerrar();
      puerta.complete();
      await poniendo;
    }, (Object _, StackTrace _) {});

    expect(estado.error, isNull, reason: 'la abandono el usuario, no fallo');
  });

  test('un mix largo sigue sonando donde se dejo, y se dice', () async {
    final Elemento mix = Elemento(
      nombre: 'Mix entero [m1].opus',
      uri: 'content://audio/mix',
      duracion: 3600,
      tamano: 100,
      audio: true,
    );
    biblioteca = '{"ok":true,"elementos":[{"nombre":"Mix entero [m1].opus","tamano":100,'
        '"duracion":3600,"audio":true,"uri":"content://audio/mix"}]}';
    SharedPreferences.setMockInitialValues(<String, Object>{
      'posiciones_audio_v1': '{"content://audio/mix":${const Duration(minutes: 40).inMilliseconds}}',
    });
    final EstadoReproductor estado = EstadoReproductor.instancia;

    await runZonedGuarded(() async {
      unawaited(estado.reproducirLista(<Elemento>[mix], 0));
      for (int i = 0; i < 20 && motorFalso.saltos.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await estado.cerrar();
    }, (Object _, StackTrace _) {});

    expect(motorFalso.saltos, contains(const Duration(minutes: 40)));
    expect(estado.consumirRetomada(), const Duration(minutes: 40));
    expect(estado.consumirRetomada(), isNull, reason: 'se avisa una sola vez');
  });

  group('el ecualizador de Android que a veces no esta', () {
    // En el telefono, al abrir, el plugin preguntaba por las bandas antes de
    // que Android hubiera creado el ecualizador: NullPointerException, la
    // carga fallaba, y el motor se quedaba con esa activacion rota.
    final PlatformException delEcualizador =
        PlatformException(code: 'Error', message: falloDelEcualizadorEnAndroid);
    const List<Duration> sinEsperar = <Duration>[Duration.zero, Duration.zero];

    test('se reinicia el motor y se vuelve a cargar', () async {
      int intentos = 0;
      int reinicios = 0;
      await EstadoReproductor.cargarConReintentos(
        () async {
          if (++intentos < 3) throw delEcualizador;
        },
        reiniciar: () async => reinicios++,
        sigueVigente: () => true,
        esperas: sinEsperar,
      );

      expect(intentos, 3);
      expect(reinicios, 2, reason: 'sin reiniciar, el motor repite el fallo guardado');
    });

    test('cualquier otro fallo se cuenta a la primera', () async {
      int intentos = 0;
      final Future<void> carga = EstadoReproductor.cargarConReintentos(
        () async {
          intentos++;
          throw PlatformException(code: 'Error', message: 'Source error: el archivo no existe');
        },
        reiniciar: () async => fail('no hay nada que reiniciar'),
        sigueVigente: () => true,
        esperas: sinEsperar,
      );

      await expectLater(carga, throwsA(isA<PlatformException>()));
      expect(intentos, 1, reason: 'esperar no arregla un archivo borrado');
    });

    test('si el usuario ya pidio otra cosa, no se insiste', () async {
      int intentos = 0;
      final Future<void> carga = EstadoReproductor.cargarConReintentos(
        () async {
          intentos++;
          throw delEcualizador;
        },
        reiniciar: () async {},
        sigueVigente: () => false,
        esperas: sinEsperar,
      );

      await expectLater(carga, throwsA(isA<PlatformException>()));
      expect(intentos, 1, reason: 'insistir pisaria lo que el usuario acaba de poner');
    });

    test('al abrir la app, la sesion se retoma aunque el ecualizador falle', () async {
      // El caso exacto del telefono, pasando por el just_audio de verdad.
      SharedPreferences.setMockInitialValues(<String, Object>{
        EstadoReproductor.claveSesion: jsonEncode(<String, dynamic>{
          'uris': <String>['content://audio/1', 'content://audio/2'],
          'indice': 0,
          'posicion': 0,
        }),
      });
      biblioteca = _conCanciones;
      motorFalso.fallosDelEcualizador = 1;
      final EstadoReproductor estado = EstadoReproductor.instancia;

      await estado.restaurarSesion();

      expect(estado.motor.audioSources.length, 2, reason: 'el motor tiene la cola');
      expect(estado.cola.length, 2);
      expect(motorFalso.activaciones, greaterThanOrEqualTo(2),
          reason: 'la primera activacion se tiro y se hizo otra desde cero');
    });

    test('si no se recupera, la pantalla no ensena una cancion que no va a sonar', () async {
      // Antes la pantalla se quedaba con la cancion retomada y el boton de
      // pausa, pero el motor no tenia nada: tocar play no hacia nada.
      SharedPreferences.setMockInitialValues(<String, Object>{
        EstadoReproductor.claveSesion: jsonEncode(<String, dynamic>{
          'uris': <String>['content://audio/1'],
          'indice': 0,
          'posicion': 0,
        }),
      });
      biblioteca = _conCanciones;
      motorFalso.fallosDelEcualizador = 99;
      final EstadoReproductor estado = EstadoReproductor.instancia;

      await estado.restaurarSesion();

      expect(estado.actual, isNull);
      expect(estado.cola, isEmpty);
    });
  });

  group('calidad de origen', () {
    test('la etiqueta dice lo que llego, no en que se guardo', () {
      expect(const CalidadAudio(codec: 'opus', kbps: 127, hz: 48000).etiqueta, 'Opus 127 kb/s');
      expect(const CalidadAudio(codec: 'aac', kbps: 160).etiqueta, 'AAC 160 kb/s');
      expect(const CalidadAudio(codec: 'flac').etiqueta, 'FLAC · sin perdida');
      expect(const CalidadAudio(codec: 'flac', hz: 96000).etiqueta, 'FLAC · 96 kHz');
      // Lo que salio del archivo del remix de Audius: 24 bits a 48 kHz.
      expect(const CalidadAudio(codec: 'wav', bits: 24, hz: 48000).etiqueta, 'WAV · 24 bits · 48 kHz');
      // Lo tipico de una fuente no se da por comprobado.
      expect(CalidadAudio.tipicaDeYoutube.etiqueta, 'Opus ~127 kb/s');
    });

    test('los niveles separan lo que se midio', () {
      expect(const CalidadAudio(codec: 'flac', hz: 96000).nivel, NivelCalidad.hiRes);
      expect(const CalidadAudio(codec: 'wav', bits: 24, hz: 48000).nivel, NivelCalidad.hiRes,
          reason: '24 bits ya es mas que un CD aunque la frecuencia sea la normal');
      expect(const CalidadAudio(codec: 'wav', bits: 16, hz: 44100).nivel, NivelCalidad.sinPerdida);
      expect(const CalidadAudio(codec: 'flac', hz: 44100).nivel, NivelCalidad.sinPerdida);
      expect(const CalidadAudio(codec: 'aac', kbps: 160).nivel, NivelCalidad.alta);
      expect(const CalidadAudio(codec: 'opus', kbps: 127).nivel, NivelCalidad.buena);
      expect(const CalidadAudio(codec: 'mp3', kbps: 64).nivel, NivelCalidad.basica);
    });

    test('sin perdida gana siempre; entre comprimidos, el bitrate', () {
      const CalidadAudio youtube = CalidadAudio(codec: 'opus', kbps: 127);
      const CalidadAudio soundcloud = CalidadAudio(codec: 'aac', kbps: 160);
      const CalidadAudio archive = CalidadAudio(codec: 'flac');
      expect(soundcloud.mejorQue(youtube), isTrue);
      expect(archive.mejorQue(soundcloud), isTrue);
      expect(youtube.mejorQue(soundcloud), isFalse);
    });

    test('un Opus a 127 suena mejor que un MP3 a 128, y asi se ordena', () {
      const CalidadAudio mp3 = CalidadAudio(codec: 'mp3', kbps: 128);
      expect(CalidadAudio.tipicaDeYoutube.mejorQue(mp3), isTrue);
      expect(const CalidadAudio(codec: 'mp3', kbps: 320).mejorQue(CalidadAudio.tipicaDeYoutube), isTrue);
    });

    test('el formato se ajusta al origen, y se dice', () {
      const Ajustes mp3 = Ajustes(url: '', soloAudio: true, formatoAudio: 'mp3');
      const CalidadAudio entero = CalidadAudio(codec: 'wav');
      final ({Ajustes ajustes, String? motivo}) a = formatoSegunOrigen(mp3, entero);
      expect(a.ajustes.formatoAudio, 'flac');
      expect(a.motivo, contains('sin perdida'));

      final ({Ajustes ajustes, String? motivo}) b = formatoSegunOrigen(
          mp3.copiar(formatoAudio: 'wav'), CalidadAudio.tipicaDeYoutube);
      // Comprimido en origen: tal cual, ni inflado ni comprimido otra vez.
      expect(b.ajustes.formatoAudio, 'best');

      // Sin saber el origen, o bajando video, no se toca nada.
      expect(formatoSegunOrigen(mp3, null).motivo, isNull);
      expect(formatoSegunOrigen(mp3.copiar(soloAudio: false), entero).motivo, isNull);
    });

    test('el consejo de formato no deja inflar ni desperdiciar', () {
      const CalidadAudio comprimido = CalidadAudio(codec: 'opus', kbps: 127);
      const CalidadAudio entero = CalidadAudio(codec: 'flac');
      expect(consejoDeFormato(comprimido, 'flac'), contains('sonara igual'));
      expect(consejoDeFormato(comprimido, 'mp3'), contains('Original'));
      expect(consejoDeFormato(comprimido, 'best'), isNull);
      expect(consejoDeFormato(comprimido, 'opus'), isNull, reason: 'el mismo codec se copia');
      expect(consejoDeFormato(const CalidadAudio(codec: 'aac', kbps: 160), 'm4a'), isNull);
      expect(consejoDeFormato(entero, 'mp3'), contains('FLAC'));
      expect(consejoDeFormato(entero, 'flac'), isNull);
    });
  });

  group('es la misma cancion', () {
    test('con las palabras buscadas en el titulo o el autor', () {
      expect(pareceLaMisma('armin sarabande',
          titulo: 'Sarabande (feat. Anna Timofei)', autor: 'Armin van Buuren'), isTrue);
      expect(pareceLaMisma('armin sarabande', titulo: 'Blah Blah Blah', autor: 'Armin'), isFalse);
    });

    test('un remix o un directo no es la cancion, salvo que se pida', () {
      expect(pareceLaMisma('sarabande', titulo: 'Sarabande (Deka Remix)'), isFalse);
      expect(pareceLaMisma('sarabande', titulo: 'Sarabande - Live at Tomorrowland'), isFalse);
      expect(pareceLaMisma('sarabande remix', titulo: 'Sarabande (Deka Remix)'), isTrue);
    });

    test('las tildes y las mayusculas no cuentan', () {
      expect(pareceLaMisma('corazon partio', titulo: 'CORAZÓN PARTÍO'), isTrue);
    });

    test('el objetivo sale de YouTube Music o del titulo del video', () {
      final Objetivo video = objetivoDe(
        titulo: 'Bad Bunny - Tití Me Preguntó (Video Oficial)',
        autor: 'BadBunnyVEVO',
        duracion: 260,
        deYoutubeMusic: false,
      );
      expect((video.artista, video.tema), ('Bad Bunny', 'Tití Me Preguntó'));
      final Objetivo canal = objetivoDe(titulo: 'Fuze [Official Audio]', autor: 'Jay Eskar - Topic', deYoutubeMusic: false);
      expect((canal.artista, canal.tema), ('Jay Eskar', 'Fuze'));
      final Objetivo musica = objetivoDe(titulo: 'Tití Me Preguntó', autor: 'Bad Bunny', duracion: 243, deYoutubeMusic: true);
      expect(musica.consulta, 'Bad Bunny Tití Me Preguntó');

      bool es(String titulo, {String autor = '', double duracion = 0, bool esVideo = false}) =>
          esElObjetivo(musica, 'te quiero ver pero no', titulo: titulo, autor: autor, duracion: duracion, esVideo: esVideo);
      expect(es('Titi Me Pregunto', autor: 'Bad Bunny', duracion: 245), isTrue);
      expect(es('Bad Bunny - Tití Me Preguntó (Video Oficial)', duracion: 280, esVideo: true), isTrue,
          reason: 'el videoclip dura mas y vale igual');
      expect(es('Titi Me Pregunto', autor: 'Bad Bunny', duracion: 280), isFalse, reason: 'otra version, mas larga');
      expect(es('Titi Me Pregunto (Remix)', autor: 'Bad Bunny', duracion: 243), isFalse, reason: 'un remix no es');
      expect(es('Titi Me Pregunto', autor: 'Karaoke Hits', duracion: 243), isFalse, reason: 'otro artista');
      expect(es('Me Porto Bonito', autor: 'Bad Bunny', duracion: 243), isFalse);

      expect(hayQueBuscarElObjetivo(musica, 'te quiero ver pero no'), isTrue, reason: 'era un trozo de la letra');
      expect(hayQueBuscarElObjetivo(musica, 'titi me pregunto'), isFalse, reason: 'ya se busco por el titulo');
    });

    test('artista - cancion se separa, y vale en los dos ordenes', () {
      final Consulta c = separarConsulta('Bad Bunny - Titi Me Pregunto');
      expect(c.separada, isTrue);
      expect(c.comoSeLee, (artista: 'Bad Bunny', tema: 'Titi Me Pregunto'));
      expect(separarConsulta('Fuze by Jay Eskar').comoSeLee, (artista: 'Jay Eskar', tema: 'Fuze'));
      expect(separarConsulta('fuze jay eskar remix').separada, isFalse, reason: 'sin separador no se adivina');
      expect(separarConsulta('ac-dc thunderstruck').separada, isFalse, reason: 'un guion pegado no separa');

      expect(pareceLaMisma('Bad Bunny - Titi Me Pregunto', titulo: 'TITÍ ME PREGUNTÓ', autor: 'Bad Bunny'), isTrue);
      expect(pareceLaMisma('Titi Me Pregunto - Bad Bunny', titulo: 'Bad Bunny - Tití Me Preguntó'), isTrue,
          reason: 'al reves tambien');
      expect(pareceLaMisma('Bad Bunny - Titi Me Pregunto', titulo: 'Me Porto Bonito', autor: 'Bad Bunny'), isFalse,
          reason: 'otra cancion del mismo artista');
      expect(pareceLaMisma('Bad Bunny - Titi Me Pregunto', titulo: 'Titi Me Pregunto', autor: 'Karaoke Hits'),
          isFalse, reason: 'la cancion de otro artista');
    });
  });

  testWidgets('lo que no parece la cancion buscada va plegado debajo', (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion uno');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('Cancion uno'), findsOneWidget);
    expect(find.text('Cancion dos'), findsNothing);
    await tester.tap(find.text('Ver 1 resultado mas (no parecen «cancion uno»)'));
    await tester.pumpAndSettle();
    expect(find.text('Cancion dos'), findsOneWidget);
  });

  group('el nombre que se ensenia', () {
    // Casos sacados de la biblioteca de verdad del telefono.
    test('las etiquetas buenas mandan sobre el nombre del archivo', () {
      final ({String artista, String tema}) n = nombreVisible('Te Olvidare [k9xV2H_Ae9g].mp3',
          titulo: 'Te Olvidare', artista: 'Antologia, Miguel Mans');
      expect(n.artista, 'Antologia, Miguel Mans', reason: 'antes salia sin artista');
      expect(n.tema, 'Te Olvidare');
    });

    test('si el titulo aun lleva «Artista - Tema», el artista de la etiqueta es el canal', () {
      final ({String artista, String tema}) n = nombreVisible(
          'Piso 21 - Puntos Suspensivos (Audio) [KgMdDclEyN].mp3',
          titulo: 'Piso 21 - Puntos Suspensivos (Audio)',
          artista: 'TheStruckFernVEVO');
      expect(n.artista, 'Piso 21');
      expect(n.tema, 'Puntos Suspensivos', reason: 'sin la coletilla');
    });

    test('una etiqueta mal codificada no gana al archivo', () {
      final ({String artista, String tema}) n = nombreVisible(
          'Wuicho Kun & Orión - En el Próximo Big Bang [x].mp3',
          titulo: 'En el Pr\u9ad5imo Big Bang',
          artista: 'Wuicho Kun & Ori\u9ac7');
      expect(n.artista, 'Wuicho Kun & Orión');
      expect(n.tema, 'En el Próximo Big Bang');
    });

    test('los nombres en coreano no se toman por mal codificados', () {
      final ({String artista, String tema}) n = nombreVisible('(로제) ROSÉ - messy [2097].mp3',
          titulo: 'messy (from the movie F1)', artista: '(로제) ROSÉ');
      expect(n.artista, '(로제) ROSÉ');
      expect(n.tema, 'messy (from the movie F1)');
    });

    test('el artista con el disco pegado y los canales «Topic» se arreglan', () {
      expect(nombreVisible('x.mp3', titulo: 'Mentira La Verdad', artista: 'AIRBAG - Cicatrices').artista,
          'AIRBAG');
      expect(nombreVisible('x.mp3', titulo: 'Bohemian Rhapsody', artista: 'Queen - Topic').artista,
          'Queen');
    });

    test('sin etiquetas se parte el nombre del archivo, como siempre', () {
      final ({String artista, String tema}) n =
          nombreVisible('Alex Warren - Eternity (Official Video) [abc].mp3');
      expect(n.artista, 'Alex Warren');
      expect(n.tema, 'Eternity');
    });
  });

  group('secciones de la biblioteca', () {
    final DateTime ahora = DateTime(2026, 9, 28, 12);
    int dia(int y, int m, int d) => DateTime(y, m, d, 10).millisecondsSinceEpoch ~/ 1000;

    test('por fecha, en tramos que se entienden', () {
      expect(seccionPorFecha(dia(2026, 9, 28), ahora), 'Hoy');
      expect(seccionPorFecha(dia(2026, 9, 27), ahora), 'Ayer');
      expect(seccionPorFecha(dia(2026, 9, 23), ahora), 'Esta semana');
      expect(seccionPorFecha(dia(2026, 9, 3), ahora), 'Este mes');
      expect(seccionPorFecha(dia(2026, 8, 14), ahora), 'Agosto 2026');
      expect(seccionPorFecha(0, ahora), 'Antes');
    });

    test('por letra, sin tildes y con lo demas bajo #', () {
      expect(seccionPorLetra('Ángeles'), 'A');
      expect(seccionPorLetra('zoe'), 'Z');
      expect(seccionPorLetra('10.000 Razones'), '#');
      expect(seccionPorLetra('사랑'), '#');
    });

    test('el resumen dice cuantas, cuanto duran y cuanto ocupan', () {
      final List<Elemento> dos = <Elemento>[
        const Elemento(nombre: 'a.mp3', uri: 'u1', duracion: 1800, tamano: 1048576, audio: true),
        const Elemento(nombre: 'b.mp3', uri: 'u2', duracion: 2400, tamano: 1048576, audio: true),
      ];
      expect(PantallaBibliotecaState.resumen(dos, audio: true), '2 canciones · 1 h 10 min · 2.0 MB');
    });
  });

  testWidgets('la biblioteca parte por fechas y reproduce todo desde arriba',
      (WidgetTester tester) async {
    final int hoy = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    biblioteca = '{"ok":true,"elementos":['
        '{"nombre":"Piso 21 - Puntos Suspensivos (Audio) [k].mp3","titulo":"Piso 21 - Puntos Suspensivos (Audio)",'
        '"artista":"TheStruckFernVEVO","fecha":$hoy,"tamano":100,"duracion":200,"audio":true,"uri":"content://audio/1"},'
        '{"nombre":"Vieja [v].mp3","titulo":"Vieja","artista":"Alguien","fecha":0,'
        '"tamano":100,"duracion":100,"audio":true,"uri":"content://audio/2"}]}';
    comoElTelefono(tester);
    await abrirBiblioteca(tester);

    // Lo que se ve sale de las etiquetas, no del nombre del archivo.
    expect(find.text('Puntos Suspensivos'), findsOneWidget);
    expect(find.textContaining('Piso 21  ·'), findsOneWidget);
    expect(find.text('HOY'), findsOneWidget);
    expect(find.text('ANTES'), findsOneWidget);
    expect(find.textContaining('2 canciones'), findsOneWidget);

    await tester.tap(find.text('Reproducir'));
    await tester.pumpAndSettle();
    expect(EstadoReproductor.instancia.cola.length, 2);
    expect(EstadoReproductor.instancia.actual?.elemento?.uri, 'content://audio/1',
        reason: 'reproducir empieza por la primera que se ve');
  });

  testWidgets('en orden alfabetico sale el indice y lleva a su letra', (WidgetTester tester) async {
    final StringBuffer json = StringBuffer('{"ok":true,"elementos":[');
    final List<String> temas = <String>[
      for (final String l in <String>['A', 'B', 'C', 'M', 'Z'])
        for (int i = 0; i < 6; i++) '$l tema $i',
    ];
    for (int i = 0; i < temas.length; i++) {
      json.write('${i == 0 ? '' : ','}{"nombre":"${temas[i]}.mp3","titulo":"${temas[i]}",'
          '"artista":"X","fecha":0,"tamano":1,"duracion":1,"audio":true,"uri":"content://audio/$i"}');
    }
    json.write(']}');
    biblioteca = json.toString();
    comoElTelefono(tester);
    await abrirBiblioteca(tester);

    await tester.tap(find.byTooltip('Ordenar'));
    await tester.pumpAndSettle();
    // Se toca el elemento del menu y no su texto, que va desplazado en la fila.
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<Orden>, 'A - Z'));
    await tester.pumpAndSettle();

    final Finder indice = find.byWidgetPredicate(
        (Widget w) => w is Semantics && w.properties.label == 'Indice alfabetico');
    expect(indice, findsOneWidget);
    expect(find.text('Z tema 0'), findsNothing, reason: 'la Z queda muy abajo');

    await tester.tap(find.descendant(of: indice, matching: find.text('Z')));
    await tester.pumpAndSettle();
    expect(find.text('Z tema 0'), findsOneWidget, reason: 'el indice lleva a la Z');
  });

  testWidgets('tocar una cancion de la biblioteca deja las demas en cola',
      (WidgetTester tester) async {
    // El fallo: el reproductor, al abrirse, volvia a poner la cancion sola si
    // el motor avisaba antes de su posicion en la cola nueva. Sin cola no habia
    // siguiente, y la cola vieja ensenaba la portada de otra cancion.
    biblioteca = _conCanciones;
    comoElTelefono(tester);
    await abrirBiblioteca(tester);
    final EstadoReproductor estado = EstadoReproductor.instancia;

    await tester.tap(find.text('Bailando'));
    await tester.pumpAndSettle();
    // La carga del motor pasa por canales que necesitan tiempo real, no el
    // reloj de mentira de la prueba.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 800)));
    await tester.pumpAndSettle();
    expect(estado.actual?.elemento?.uri, 'content://audio/2');
    expect(estado.motor.audioSources.length, 3, reason: 'la cola entera, no solo esa');
    expect(estado.haySiguiente, isTrue);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Amame'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 800)));
    await tester.pumpAndSettle();
    expect(estado.actual?.elemento?.uri, 'content://audio/3',
        reason: 'la que se toco, no la de antes');
    expect(estado.motor.audioSources.length, 3);
    expect(estado.cola.length, estado.motor.audioSources.length,
        reason: 'la cola de la app y la del motor, siempre la misma');

    // En pausa al acabar: si se queda «sonando», la preparacion de la prueba
    // siguiente espera a que pare y se cuelga.
    await tester.runAsync(estado.motor.pause);
  });

  test('las listas se pueden deshacer: borrar, quitar y anadir varias', () async {
    final Listas listas = Listas.instancia;
    await listas.crear('Fiesta');
    expect(await listas.anadirVarias('Fiesta', <String>['u1', 'u2', 'u3']), 3);
    expect(await listas.anadirVarias('Fiesta', <String>['u2', 'u4']), 1, reason: 'sin repetir');

    final int sitio = await listas.quitar('Fiesta', 'u2');
    expect(sitio, 1);
    await listas.reponer('Fiesta', 'u2', sitio);
    expect(listas.contenido('Fiesta'), <String>['u1', 'u2', 'u3', 'u4'], reason: 'en su sitio');

    final List<String> tenia = await listas.borrar('Fiesta');
    expect(listas.nombres, isNot(contains('Fiesta')));
    await listas.restaurar('Fiesta', tenia);
    expect(listas.contenido('Fiesta'), <String>['u1', 'u2', 'u3', 'u4']);
  });

  testWidgets('borrar una lista pregunta antes y deja deshacerlo', (WidgetTester tester) async {
    await Listas.instancia.crear('Para correr');
    await abrirBiblioteca(tester);
    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Listas'));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Listas'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Mas opciones'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Eliminar lista'));
    await tester.pumpAndSettle();
    // Pregunta, y si se cancela no pasa nada.
    expect(find.text('¿Eliminar «Para correr»?'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(Listas.instancia.nombres, contains('Para correr'));

    await tester.tap(find.byTooltip('Mas opciones'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Eliminar lista'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Eliminar lista'));
    await tester.pumpAndSettle();
    expect(Listas.instancia.nombres, isNot(contains('Para correr')));

    await tester.tap(find.text('Deshacer'));
    await tester.pumpAndSettle();
    expect(Listas.instancia.nombres, contains('Para correr'));
  });

  testWidgets('mantener pulsado elige varias y se anaden a una lista de golpe',
      (WidgetTester tester) async {
    biblioteca = _conCanciones;
    await Listas.instancia.crear('Favoritas');
    await abrirBiblioteca(tester);

    await tester.longPress(find.text('Bailando'));
    await tester.pumpAndSettle();
    expect(find.text('1 seleccionada'), findsOneWidget);
    await tester.tap(find.text('Amame'));
    await tester.pumpAndSettle();
    expect(find.text('2 seleccionadas'), findsOneWidget);

    await tester.tap(find.byTooltip('Anadir a lista'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Favoritas'));
    await tester.pumpAndSettle();

    expect(Listas.instancia.contenido('Favoritas'),
        unorderedEquals(<String>['content://audio/2', 'content://audio/3']));
    expect(find.text('2 anadidas a «Favoritas»'), findsOneWidget);
    expect(find.text('Buscar en lo que tienes'), findsOneWidget, reason: 'sale del modo seleccion');
  });

  group('me gusta y listas automaticas', () {
    test('el corazon se guarda y «Me gusta» va de lo ultimo a lo primero', () async {
      final Favoritas favoritas = Favoritas.instancia;
      expect(await favoritas.alternar('content://audio/1'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(await favoritas.alternar('content://audio/3'), isTrue);
      expect(favoritas.contiene('content://audio/1'), isTrue);

      final List<Elemento> me = await ListaAuto.meGusta.pistas(_biblioteca3);
      expect(me.map((Elemento e) => e.uri).toList(), <String>['content://audio/3', 'content://audio/1']);

      expect(await favoritas.alternar('content://audio/1'), isFalse, reason: 'se desmarca');
      expect((await ListaAuto.meGusta.pistas(_biblioteca3)).length, 1);
    });

    test('lo escuchado sale en recientes y lo demas en sin escuchar', () async {
      await Catalogo.instancia.anotarEscucha('content://audio/2');
      final List<Elemento> oidas = await ListaAuto.recientes.pistas(_biblioteca3);
      final List<Elemento> sin = await ListaAuto.nuncaEscuchadas.pistas(_biblioteca3);
      expect(oidas.map((Elemento e) => e.uri), <String>['content://audio/2']);
      expect(sin.map((Elemento e) => e.uri), <String>['content://audio/1', 'content://audio/3']);
    });

    test('sin perdida sale de la calidad con que llego cada cancion', () async {
      await Catalogo.instancia.anotarCalidad('content://audio/3', const CalidadAudio(codec: 'flac'));
      await Catalogo.instancia.anotarCalidad('content://audio/1', const CalidadAudio(codec: 'opus', kbps: 127));
      final List<Elemento> enteras = await ListaAuto.sinPerdida.pistas(_biblioteca3);
      expect(enteras.map((Elemento e) => e.uri), <String>['content://audio/3']);
    });

    test('borrar una descarga la quita de Me gusta', () async {
      await Favoritas.instancia.alternar('content://audio/2');
      await Catalogo.instancia.olvidar('content://audio/2');
      expect(await Catalogo.instancia.favoritas(), isEmpty);
    });

    testWidgets('las listas automaticas salen en Listas y se abren', (WidgetTester tester) async {
      biblioteca = _conCanciones;
      // El catalogo es una base de datos de verdad: necesita tiempo real, no
      // el reloj de mentira de la prueba, o se queda esperando para siempre.
      await tester.runAsync(() => Favoritas.instancia.alternar('content://audio/2'));
      await abrirBiblioteca(tester);
      await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Listas'));
      await tester.tap(find.widgetWithText(ChoiceChip, 'Listas'));
      await tester.pumpAndSettle();

      expect(find.text('Me gusta'), findsOneWidget);
      expect(find.text('TUS LISTAS'), findsOneWidget);
      await tester.tap(find.text('Me gusta'));
      await tester.pump();
      for (int i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Bailando'), findsOneWidget);
      expect(find.text('1 cancion  ·  1:40'), findsOneWidget);
    });
  });

  group('atajos del icono y widget', () {
    int pestanaVisible(WidgetTester tester) =>
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;

    testWidgets('el atajo Descargar abre esa pestania', (WidgetTester tester) async {
      atajo = 'descargar';
      await abrirInicio(tester);
      await tester.pumpAndSettle();

      expect(pestanaVisible(tester), 1);
      expect(find.text('Busca o pega un enlace'), findsOneWidget);
      expect(llamadas.where((MethodCall l) => l.method == 'atajoPendiente'), isNotEmpty);
    });

    testWidgets('sin atajo la app abre en Inicio como siempre', (WidgetTester tester) async {
      await abrirInicio(tester);
      expect(pestanaVisible(tester), 0);
    });

    testWidgets('Aleatorio sin canciones lo explica en vez de no hacer nada',
        (WidgetTester tester) async {
      atajo = 'aleatorio';
      await abrirInicio(tester);
      await tester.pumpAndSettle();

      expect(pestanaVisible(tester), 2);
      expect(find.textContaining('Todavia no tienes canciones'), findsOneWidget);
      expect(EstadoReproductor.instancia.cola, isEmpty);
    });

    testWidgets('Me gusta vacio avisa de como llenarlo', (WidgetTester tester) async {
      biblioteca = _conCanciones;
      atajo = 'me_gusta';
      await abrirInicio(tester);
      // El catalogo es una base de datos de verdad: necesita tiempo real.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(find.textContaining('Aun no tienes canciones en Me gusta'), findsOneWidget);
      expect(EstadoReproductor.instancia.cola, isEmpty);
    });

    test('quien pide retomar mientras se retoma espera a esa misma vuelta', () async {
      // Es lo que hace «Continuar»: llega mientras la app ya esta retomando.
      // Antes la segunda peticion volvia al instante sin nada cargado.
      SharedPreferences.setMockInitialValues(<String, Object>{
        EstadoReproductor.claveSesion: jsonEncode(<String, dynamic>{
          'uris': <String>['content://audio/1', 'content://audio/2'],
          'indice': 1,
          'posicion': 0,
        }),
      });
      biblioteca = _conCanciones;
      final EstadoReproductor estado = EstadoReproductor.instancia;
      final Completer<void> puerta = Completer<void>();
      frenoBiblioteca = puerta.future;

      final Future<void> primera = estado.restaurarSesion();
      final Future<void> segunda = estado.restaurarSesion();
      await Future<void>.delayed(Duration.zero);
      expect(estado.cola, isEmpty, reason: 'aun leyendo la biblioteca');
      puerta.complete();
      await segunda;

      expect(estado.actual?.elemento?.uri, 'content://audio/2');
      await primera;
    });

    test('continuar sin nada guardado dice que no habia nada', () async {
      biblioteca = _conCanciones;
      expect(await EstadoReproductor.instancia.continuar(), isFalse);
    });

    test('el widget recibe la cancion con tema y artista por separado', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        EstadoReproductor.claveSesion: jsonEncode(<String, dynamic>{
          'uris': <String>['content://audio/2'],
          'indice': 0,
          'posicion': 0,
        }),
      });
      biblioteca = '{"ok":true,"elementos":['
          '{"nombre":"Shakira - Bailando [c2].mp3","tamano":100,"duracion":100,'
          '"audio":true,"uri":"content://audio/2"}]}';
      final EstadoReproductor estado = EstadoReproductor.instancia;
      expect(ContenidoWidget.de(estado).titulo, isNull, reason: 'sin nada puesto');

      SincroWidget.reiniciar();
      addTearDown(SincroWidget.empezar(estado));
      await estado.restaurarSesion();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final ContenidoWidget ahora = ContenidoWidget.de(estado);
      expect(ahora.titulo, 'Bailando');
      expect(ahora.artista, 'Shakira');
      expect(ahora.sonando, isFalse);
      final Iterable<MethodCall> pintados =
          llamadas.where((MethodCall l) => l.method == 'actualizarWidget');
      expect(pintados.first.arguments['titulo'], isNull, reason: 'primero, cerrado');
      expect(pintados.last.arguments['titulo'], 'Bailando');
      expect(pintados.last.arguments['artista'], 'Shakira');
    });

    test('el widget no se repinta si no cambia lo que ensenia', () async {
      SincroWidget.reiniciar();
      final EstadoReproductor estado = EstadoReproductor.instancia;
      addTearDown(SincroWidget.empezar(estado));
      await Future<void>.delayed(Duration.zero);
      final int antes = llamadas.where((MethodCall l) => l.method == 'actualizarWidget').length;
      // Avisos del reproductor que no cambian nada visible.
      estado.reiniciar();
      estado.reiniciar();
      await Future<void>.delayed(Duration.zero);
      expect(llamadas.where((MethodCall l) => l.method == 'actualizarWidget').length, antes);
    });

    test('los botones del widget llegan a quien los atiende', () async {
      final List<String> pulsados = <String>[];
      Nucleo.escucharVentanaFlotante();
      Nucleo.alPulsarWidget = (String accion) async => pulsados.add(accion);
      addTearDown(() => Nucleo.alPulsarWidget = null);

      for (final String boton in <String>['anterior', 'alternar', 'siguiente']) {
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
          _canal.name,
          _canal.codec.encodeMethodCall(MethodCall('widget', boton)),
          (ByteData? _) {},
        );
      }
      expect(pulsados, <String>['anterior', 'alternar', 'siguiente']);
    });

    test('siguiente sin cola no rompe nada', () async {
      await Atajos.pulsarWidget('siguiente');
      await Atajos.pulsarWidget('desconocido');
      expect(EstadoReproductor.instancia.actual, isNull);
    });
  });

  group('fundido entre canciones', () {
    double volumen(int posicion, {int total = 200, int fundido = 6, bool entrando = false}) =>
        EstadoReproductor.volumenConFundido(
          posicion: Duration(seconds: posicion),
          total: Duration(seconds: total),
          fundido: Duration(seconds: fundido),
          entrando: entrando,
        );

    test('apagado no toca el volumen nunca', () {
      expect(volumen(199, fundido: 0), 1);
      expect(volumen(0, fundido: 0, entrando: true), 1);
    });

    test('baja en los ultimos segundos hasta casi nada', () {
      expect(volumen(100), 1, reason: 'a mitad, entero');
      expect(volumen(194), 1, reason: 'justo antes del fundido');
      expect(volumen(197), closeTo(0.5, 0.001));
      expect(volumen(200), 0);
    });

    test('la que entra tras un fundido sube desde cero', () {
      expect(volumen(0, entrando: true), 0);
      expect(volumen(3, entrando: true), closeTo(0.5, 0.001));
      expect(volumen(6, entrando: true), 1);
      expect(volumen(0), 1, reason: 'elegida a mano empieza entera');
    });

    test('una pista muy corta no se apaga entera', () {
      expect(volumen(8, total: 10), 1);
    });

    test('lo elegido se guarda y se recupera al abrir', () async {
      final EstadoReproductor estado = EstadoReproductor.instancia;
      expect(estado.fundido, Duration.zero, reason: 'viene apagado');
      await estado.ponerFundido(const Duration(seconds: 8));
      final SharedPreferences memoria = await SharedPreferences.getInstance();
      expect(memoria.getInt(EstadoReproductor.claveFundido), 8);

      estado.reiniciar();
      expect(estado.fundido, Duration.zero);
      await estado.recuperarFundido();
      expect(estado.fundido, const Duration(seconds: 8));
    });

    testWidgets('se elige desde su hoja', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: const Scaffold(body: HojaFundido())));
      expect(find.text('Apagado'), findsOneWidget);
      await tester.tap(find.text('4 s'));
      await tester.pumpAndSettle();
      expect(EstadoReproductor.instancia.fundido, const Duration(seconds: 4));
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '4 s')).selected, isTrue);
    });
  });

  group('dj en el reproductor', () {
    /// Seis canciones con artista distinto y energia creciente al reves.
    final List<Elemento> seis = <Elemento>[
      for (int i = 0; i < 6; i++)
        Elemento(nombre: 'Grupo$i - Tema$i.mp3', uri: 'content://audio/$i', duracion: 200, tamano: 1, audio: true),
    ];
    final Map<String, Rasgos> rasgos = <String, Rasgos>{
      for (int i = 0; i < 6; i++)
        'content://audio/$i': Rasgos(
          bpm: 120,
          confianza: .5,
          energia: 1 - i / 6,
          pulsoInicioMs: 1000,
          pulsoFinMs: 190000,
        ),
    };

    testWidgets('una mezcla subiendo suena de lo suave a lo movido', (WidgetTester tester) async {
      Ritmos.instancia.ponerParaPruebas(rasgos);
      final EstadoReproductor estado = EstadoReproductor.instancia;
      await tester.runAsync(() => estado.reproducirDj(seis, modo: ModoDj.subir));
      expect(estado.cola.map((Elemento e) => e.uri).toList(), <String>[
        for (int i = 5; i >= 0; i--) 'content://audio/$i',
      ]);
      expect(estado.modoDj, ModoDj.subir);
      expect(estado.motor.audioSources.whereType<ClippingAudioSource>(), isEmpty,
          reason: 'sin el modo al compas no se recorta nada');
      await tester.runAsync(estado.motor.pause);
    });

    testWidgets('al compas, lo analizado se recorta en el pulso', (WidgetTester tester) async {
      Ritmos.instancia.ponerParaPruebas(<String, Rasgos>{
        'content://audio/0': rasgos['content://audio/0']!,
      });
      final EstadoReproductor estado = EstadoReproductor.instancia;
      await tester.runAsync(() async {
        await estado.ponerFundido(const Duration(seconds: 8));
        await estado.ponerAlCompas(true);
        await estado.reproducirLista(seis.take(2).toList(), 0);
      });
      final List<AudioSource> fuentes = estado.motor.audioSources;
      expect(fuentes.first, isA<ClippingAudioSource>());
      final ClippingAudioSource recortada = fuentes.first as ClippingAudioSource;
      expect(recortada.start, const Duration(milliseconds: 980));
      expect(recortada.end, const Duration(milliseconds: 190500));
      expect(fuentes.last, isNot(isA<ClippingAudioSource>()), reason: 'la sin analizar suena entera');
      expect((await SharedPreferences.getInstance()).getBool(EstadoReproductor.claveAlCompas), isTrue);

      // Al quitarlo se rehace la cola y vuelve a sonar entera.
      await tester.runAsync(() => estado.ponerAlCompas(false));
      expect(estado.motor.audioSources.whereType<ClippingAudioSource>(), isEmpty);
      expect(estado.actual?.elemento?.uri, 'content://audio/0');
      await tester.runAsync(estado.motor.pause);
    });

    testWidgets('ordenar la cola como DJ deja delante la que suena', (WidgetTester tester) async {
      Ritmos.instancia.ponerParaPruebas(rasgos);
      final EstadoReproductor estado = EstadoReproductor.instancia;
      await tester.runAsync(() async {
        await estado.reproducirLista(seis, 2);
        await estado.ordenarColaDj(ModoDj.bajar);
      });
      final List<String> cola = estado.cola.map((Elemento e) => e.uri).toList();
      expect(cola.first, 'content://audio/2');
      expect(cola.toSet().length, 6);
      expect(estado.modoDj, ModoDj.bajar);
      await tester.runAsync(estado.motor.pause);
    });

    testWidgets('la hoja de fundido tiene el interruptor al compas', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: const Scaffold(body: HojaFundido())));
      expect(find.text('Apagado'), findsOneWidget, reason: 'sin otra ficha Apagado');
      await tester.tap(find.text('Al compas (modo DJ)'));
      await tester.pumpAndSettle();
      expect(EstadoReproductor.instancia.alCompas, isTrue);
    });
  });

  testWidgets('cada salida de audio guarda su ecualizador y cambia sola', (WidgetTester tester) async {
    final Ecualizador eq = Ecualizador.instancia;
    addTearDown(() => tester.runAsync(eq.reiniciar));
    const SalidaAudio altavoz = SalidaAudio(TipoSalida.altavoz, modelo: 'Moto G');
    const SalidaAudio buds = SalidaAudio(TipoSalida.bluetooth, nombre: 'Galaxy Buds2');
    List<double> bandas(AndroidEqualizerParameters p) => <double>[for (final AndroidEqualizerBand b in p.bands) b.gain];
    await tester.runAsync(() async {
      await eq.reiniciar();
      await EstadoReproductor.instancia.reproducirLista(_biblioteca3.take(1).toList(), 0);
      final AndroidEqualizerParameters p = await eq.parametros;

      // La primera vez que se sabe la salida, lo que habia se queda para ella.
      await eq.aplicar(Ajuste.graves);
      await eq.cambiarSalida(altavoz);
      expect(eq.ajuste, Ajuste.graves);

      // Unos audifonos nuevos empiezan planos.
      await eq.cambiarSalida(buds);
      expect(eq.ajuste, Ajuste.plano);
      expect(bandas(p), everyElement(0));
      await eq.aplicar(Ajuste.voz);

      // Al quitarlos vuelve lo del altavoz, y al ponerlos otra vez lo suyo.
      await eq.cambiarSalida(altavoz);
      expect(eq.ajuste, Ajuste.graves);
      expect(bandas(p), Ecualizador.ganancias(p, ajuste: Ajuste.graves));
      await eq.cambiarSalida(buds);
      expect(eq.ajuste, Ajuste.voz);
      expect(bandas(p), Ecualizador.ganancias(p, ajuste: Ajuste.voz));

      // Un cable nuevo tambien empieza plano, y el altavoz nuevo con el suyo.
      await eq.cambiarSalida(const SalidaAudio(TipoSalida.cable));
      expect(eq.ajuste, Ajuste.plano);
      expect(eq.salidasConAjuste, <String>{'altavoz', 'bluetooth:galaxy buds2', 'cable'});
      await EstadoReproductor.instancia.motor.pause();
    });
  });

  test('un altavoz que suena por primera vez lleva el ajuste para altavoces', () {
    final Map<String, dynamic> estado = Ecualizador.deFabrica(SalidaAudio.altavoz);
    expect(estado['ajuste'], Ajuste.altavoz.nombre);
    expect(estado['correccion'], isNull);
  });

  group('pidele en pantalla', () {
    Future<void> abrirPidele(WidgetTester tester, String frase) async {
      comoElTelefono(tester);
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: PantallaPidele(frase: frase)));
      // La biblioteca y el catalogo responden con el reloj de verdad.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
    }

    testWidgets('un nombre que no es una peticion se busca en la biblioteca', (WidgetTester tester) async {
      biblioteca = _conCanciones;
      await abrirPidele(tester, 'bailando');
      expect(find.text('1 cancion  ·  1:40'), findsOneWidget);
      expect(find.text('Reproducir'), findsOneWidget);
    });

    testWidgets('lo que no hay en el telefono se busca en internet', (WidgetTester tester) async {
      biblioteca = _conCanciones;
      await abrirPidele(tester, 'house');
      expect(find.text('House'), findsOneWidget, reason: 'lo entendido sale en una ficha');
      expect(find.text('En tu telefono no hay nada que encaje.'), findsOneWidget);
      await tester.tap(find.text('Buscar en internet'));
      await tester.pumpAndSettle();
      expect(Nucleo.enlaceCompartido.value, 'house');
    });

    testWidgets('quitar una ficha rehace la cola', (WidgetTester tester) async {
      biblioteca = _conCanciones;
      await abrirPidele(tester, 'canciones cortas');
      expect(find.text('1 cancion  ·  1:40'), findsOneWidget, reason: 'solo la de 100 s');
      await tester.tap(find.byTooltip('Quitar Cortas (-3 min)'));
      await tester.pumpAndSettle();
      expect(find.text('3 canciones  ·  10:00'), findsOneWidget, reason: 'sin el filtro, todas');
    });

    testWidgets('sin escribir ensenia ejemplos que se pueden tocar', (WidgetTester tester) async {
      biblioteca = _conCanciones;
      await abrirPidele(tester, '');
      expect(find.text('lo que mas escucho'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
    });
  });

  /// La pestania Ver esta escondida en la app, pero se sigue probando sola.
  Future<void> abrirVer(WidgetTester tester) async {
    comoElTelefono(tester);
    await tester.pumpWidget(MaterialApp(
      theme: Tema.construir(),
      home: const Scaffold(body: PantallaVer()),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('la pestania Ver no sale mientras esta aparcada', (WidgetTester tester) async {
    await abrirInicio(tester);
    final NavigationBar barra = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(barra.destinations, hasLength(3));
    expect(find.widgetWithText(NavigationBar, 'Ver'), findsNothing);
  });

  group('anime gratis y legal', () {
    final Anime megalobox = AniList.desdeRespuesta(_aniListFalso).first;

    String lista(List<String> videos) =>
        '{"ok":true,"titulo":"Canal","resultados":[${videos.join(',')}]}';
    String video(String titulo, String url, {num duracion = 0}) =>
        '{"titulo":"$titulo","autor":"","duracion":$duracion,"url":"$url","miniatura":""}';

    test('la ficha de AniList se entiende y se limpia', () {
      expect(megalobox.titulo, 'Megalo Box');
      expect(megalobox.romaji, 'MEGALOBOX');
      expect(megalobox.sinopsis, 'Joe pelea por salir de abajo.',
          reason: 'sin etiquetas ni la nota de la fuente');
      expect(megalobox.formatoLegible, 'Serie');
      expect(megalobox.trailerYoutube, 'abc123');
      expect(megalobox.enlaces.map((EnlaceLegal e) => e.sitio), <String>['Crunchyroll'],
          reason: 'solo donde se puede ver, no sus redes');
      expect(megalobox.color, 0xFFE4A15D);
    });

    test('un error de AniList se cuenta, no se traga', () {
      expect(
        () => AniList.desdeRespuesta('{"errors":[{"message":"Too Many Requests"}]}'),
        throwsA(isA<ErrorCatalogo>()),
      );
    });

    test('la temporada sale de la fecha', () {
      expect(AniList.temporadaDe(DateTime(2026, 10, 5)), (temporada: 'FALL', anio: 2026));
      expect(AniList.temporadaDe(DateTime(2027, 1, 20)), (temporada: 'WINTER', anio: 2027));
      expect(AniList.temporadaDe(DateTime(2026, 6, 30)).temporada, 'SPRING');
    });

    test('se busca con el nombre corto, sin subtitulo ni temporada', () {
      expect(CanalesOficiales.corto('Lupin III: Part 4'), 'Lupin III');
      expect(CanalesOficiales.corto("Frieren: Beyond Journey's End"), 'Frieren');
      expect(CanalesOficiales.corto('Attack on Titan Season 2'), 'Attack on Titan');
      expect(CanalesOficiales.consultas(megalobox), <String>['Megalo Box', 'MEGALOBOX']);
    });

    test('reconoce sus videos aunque esten escritos distinto, y no los de otros', () {
      expect(CanalesOficiales.esDe('MEGALOBOX (Español Latino) | Joe salva Sachio', megalobox), isTrue);
      expect(CanalesOficiales.esDe('Megalo Box - Capítulo 1', megalobox), isTrue);
      expect(CanalesOficiales.esDe('LUPIN III Parte 6 | Capítulo 1', megalobox), isFalse);
    });

    test('de los canales salen sus listas y sus episodios completos, sin clips ni ajenos', () async {
      final String tms = CanalesOficiales.canales.first.buscarUrl('MEGALOBOX');
      listas = <String, String>{
        tms: lista(<String>[
          video('MEGALOBOX (Español Latino)', 'https://www.youtube.com/playlist?list=PL1'),
          video('MEGALOBOX | Joe vs Yuri', 'https://www.youtube.com/watch?v=clip', duracion: 173),
          video('MEGALOBOX | Capítulo 1', 'https://www.youtube.com/watch?v=ep1', duracion: 1440),
          video('Lady Oscar | Capítulo 1', 'https://www.youtube.com/watch?v=otro', duracion: 1455),
        ]),
      };

      final OfertaGratis oferta = await CanalesOficiales.buscar(megalobox);

      expect(oferta.series.map((Resultado r) => r.titulo), <String>['MEGALOBOX (Español Latino)']);
      expect(oferta.series.single.autor, 'TMS Anime Latino', reason: 'se sabe de que canal es');
      expect(oferta.episodios.map((Resultado r) => r.url), <String>['https://www.youtube.com/watch?v=ep1']);
      final Iterable<String> pedidas = llamadas
          .where((MethodCall l) => l.method == 'importarLista')
          .map((MethodCall l) => '${(l.arguments as Map<dynamic, dynamic>)['url']}');
      expect(pedidas.every((String u) => u.contains('/search?query=')), isTrue,
          reason: 'se busca dentro de cada canal, nunca en todo YouTube');
      expect(pedidas.length, CanalesOficiales.canales.length * 2);
    });

    test('las noticias y resenas largas no pasan por episodios', () async {
      listas = <String, String>{
        CanalesOficiales.canales[2].buscarUrl('MEGALOBOX'): lista(<String>[
          video('Megalobox se va | Noticias de anime Ep. 238', 'https://www.youtube.com/watch?v=n', duracion: 1260),
          video('MEGALOBOX Ep 7 - Live Review', 'https://www.youtube.com/watch?v=r', duracion: 2900),
          video('Lo mejor de MEGALOBOX', 'https://www.youtube.com/watch?v=m', duracion: 1500),
          video('MEGALOBOX | Episodio 7', 'https://www.youtube.com/watch?v=e7', duracion: 1440),
        ]),
      };
      final OfertaGratis oferta = await CanalesOficiales.buscar(megalobox);
      expect(oferta.episodios.map((Resultado r) => r.url), <String>['https://www.youtube.com/watch?v=e7']);
      expect(
        CanalesOficiales.esSerie(const Resultado(
          titulo: 'MEGALOBOX | Tráilers y clips',
          autor: '',
          duracion: 0,
          url: 'https://www.youtube.com/playlist?list=PLx',
        )),
        isFalse,
        reason: 'una lista de avances no es una serie',
      );
    });

    test('un canal que falla no deja sin los demas', () async {
      listas = <String, String>{
        CanalesOficiales.canales[0].buscarUrl('Megalo Box'): '{"ok":false,"error":"sin red"}',
        CanalesOficiales.canales[1].buscarUrl('Megalo Box'):
            lista(<String>[video('Megalo Box ep 1', 'https://www.youtube.com/watch?v=g1', duracion: 1400)]),
      };
      final OfertaGratis oferta = await CanalesOficiales.buscar(megalobox);
      expect(oferta.episodios.single.autor, 'Gundam Channel');
    });

    test('de una lista quedan los episodios, sin borrados ni avances', () async {
      const Resultado serie = Resultado(
        titulo: 'Lady Oscar',
        autor: 'TMS Anime Latino',
        duracion: 0,
        url: 'https://www.youtube.com/playlist?list=PL2',
      );
      listas = <String, String>{
        serie.url: lista(<String>[
          video('Lady Oscar | Avance', 'https://www.youtube.com/watch?v=a', duracion: 60),
          video('(sin título)', 'https://www.youtube.com/watch?v=borrado'),
          video('Lady Oscar | Capítulo 1', 'https://www.youtube.com/watch?v=c1', duracion: 1455),
          video('Lady Oscar | Capítulo 2', 'https://www.youtube.com/watch?v=c2', duracion: 1455),
        ]),
      };
      final ({List<Resultado> episodios, bool soloClips}) r = await CanalesOficiales.episodiosDe(serie);
      expect(r.soloClips, isFalse);
      expect(r.episodios.map((Resultado e) => e.url), <String>[
        'https://www.youtube.com/watch?v=c1',
        'https://www.youtube.com/watch?v=c2',
      ]);
      expect(r.episodios.first.autor, 'TMS Anime Latino');

      listas[serie.url] = lista(<String>[video('Tráiler', 'https://www.youtube.com/watch?v=t', duracion: 90)]);
      final ({List<Resultado> episodios, bool soloClips}) clips = await CanalesOficiales.episodiosDe(serie);
      expect(clips.soloClips, isTrue, reason: 'se dice, en vez de ensenar una lista vacia');
      expect(clips.episodios, hasLength(1));
    });

    test('el anime se baja como video aunque la app este en musica', () async {
      final ControlDescarga control = ControlDescarga.instancia;
      expect(control.ajustes.soloAudio, isTrue);

      await descargarComoVideo(<String>['https://www.youtube.com/watch?v=ep1']);

      final MethodCall bajada = llamadas.lastWhere((MethodCall l) => l.method == 'descargar');
      expect((bajada.arguments as Map<dynamic, dynamic>)['soloAudio'], isFalse);
      expect(control.ajustes.soloAudio, isTrue, reason: 'lo elegido para la musica no se toca');
    });

    testWidgets('la pestania Ver ensenia el anime y las series gratis', (WidgetTester tester) async {
      listas = <String, String>{
        CanalesOficiales.conSeries.first.listasUrl:
            lista(<String>[video('Lady Oscar | Subtítulo Español', 'https://www.youtube.com/playlist?list=PL2')]),
      };
      await abrirVer(tester);

      expect(find.text('COMPLETAS Y GRATIS'), findsOneWidget);
      expect(find.text('Lady Oscar | Subtítulo Español'), findsOneWidget);
      expect(find.text('ESTA TEMPORADA'), findsOneWidget);
      expect(find.text('Megalo Box'), findsWidgets);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Peliculas'));
      await tester.pumpAndSettle();
      expect(find.text('Peliculas: muy pronto'), findsOneWidget);
    });

    testWidgets('buscar un anime ensenia lo que encuentra', (WidgetTester tester) async {
      String? pedido;
      AniList.transporte = (String cuerpo) async {
        pedido = cuerpo;
        return _aniListFalso;
      };
      await abrirVer(tester);

      await tester.enterText(find.byType(TextField), 'megalo');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      expect(pedido, contains('"q":"megalo"'));
      expect(find.text('ESTA TEMPORADA'), findsNothing);
      expect(find.text('Frieren'), findsOneWidget);
    });

    testWidgets('sin AniList se explica y se puede reintentar', (WidgetTester tester) async {
      AniList.transporte = (String _) async => throw const ErrorCatalogo('Sin conexion a internet.');
      await abrirVer(tester);

      expect(find.text('Sin conexion a internet.'), findsWidgets);
      expect(find.text('Reintentar'), findsWidgets);
    });

    testWidgets('la ficha ensenia lo gratis y donde verla', (WidgetTester tester) async {
      comoElTelefono(tester);
      listas = <String, String>{
        CanalesOficiales.canales.first.buscarUrl('MEGALOBOX'):
            lista(<String>[video('MEGALOBOX (Español Latino)', 'https://www.youtube.com/playlist?list=PL1')]),
      };
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: PantallaAnime(anime: megalobox)));
      await tester.pumpAndSettle();

      expect(find.text('Joe pelea por salir de abajo.'), findsOneWidget);
      expect(find.text('Ver trailer'), findsOneWidget);
      expect(find.text('MEGALOBOX (Español Latino)'), findsOneWidget);
      expect(find.text('TMS Anime Latino · Latino o sub. en español'), findsOneWidget,
          reason: 'se sabe el idioma antes de abrirla');
      await tester.scrollUntilVisible(find.text('Crunchyroll'), 200);
      expect(find.text('DONDE VERLA'), findsOneWidget);
    });

    testWidgets('la sinopsis y los generos salen en castellano', (WidgetTester tester) async {
      comoElTelefono(tester);
      Traduccion.motor = (String ingles) async => 'Joe pelea para salir del fondo.';
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: PantallaAnime(anime: megalobox)));
      await tester.pumpAndSettle();

      expect(find.text('Joe pelea para salir del fondo.'), findsOneWidget);
      expect(find.text('Accion'), findsOneWidget);
      expect(find.text('Action'), findsNothing);

      await tester.tap(find.text('Traducida · ver original'));
      await tester.pumpAndSettle();
      expect(find.text('Joe pelea por salir de abajo.'), findsOneWidget, reason: 'el original sigue a mano');
    });

    testWidgets('si no se puede traducir queda el original, sin romper nada', (WidgetTester tester) async {
      comoElTelefono(tester);
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: PantallaAnime(anime: megalobox)));
      await tester.pumpAndSettle();

      expect(find.text('Joe pelea por salir de abajo.'), findsOneWidget);
      expect(find.textContaining('ver original'), findsNothing);
    });

    test('lo traducido se recuerda y no se vuelve a pedir', () async {
      int veces = 0;
      Traduccion.motor = (String ingles) async {
        veces++;
        return 'hola';
      };
      expect(await Traduccion.alEspanol('hello'), 'hola');
      expect(await Traduccion.alEspanol('hello'), 'hola');
      expect(veces, 1);
      expect(await Traduccion.alEspanol('   '), isNull);
      expect(Traduccion.genero('Slice of Life'), 'Vida cotidiana');
      expect(Traduccion.genero('Algo nuevo'), 'Algo nuevo', reason: 'lo desconocido se deja tal cual');
    });

    testWidgets('si no esta gratis lo dice claro', (WidgetTester tester) async {
      comoElTelefono(tester);
      listas = <String, String>{
        for (final CanalOficial canal in CanalesOficiales.canales)
          for (final String c in CanalesOficiales.consultas(megalobox)) canal.buscarUrl(c): lista(<String>[]),
      };
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: PantallaAnime(anime: megalobox)));
      await tester.pumpAndSettle();

      expect(find.textContaining('no esta gratis en los canales oficiales'), findsOneWidget);
    });
  });

  group('version 2: sonido, copias, listas seguidas y calidad', () {
    test('el indice de AutoEQ se lee y se busca por palabras, con la mejor medicion', () async {
      const String indice = '# Index\n'
          '- [Samsung Galaxy Buds2](./Rtings/HMS%20II.3%20in-ear/Samsung%20Galaxy%20Buds2) by Rtings on HMS II.3\n'
          '- [Samsung Galaxy Buds2](./oratory1990/in-ear/Samsung%20Galaxy%20Buds2) by oratory1990\n'
          '- [Sony WH-1000XM4](./oratory1990/over-ear/Sony%20WH-1000XM4) by oratory1990\n'
          'linea que no es de un modelo\n';
      final List<ModeloAudifonos> todos = AutoEq.leerIndice(indice);
      expect(todos, hasLength(3));

      final List<ModeloAudifonos> buds = AutoEq.buscar(todos, 'galaxy buds');
      expect(buds, hasLength(1), reason: 'cada modelo una vez');
      expect(buds.single.fuente, 'oratory1990', reason: 'la medicion mas fiable');
      expect(buds.single.urlCorreccion.toString(),
          endsWith('/results/oratory1990/in-ear/Samsung%20Galaxy%20Buds2/Samsung%20Galaxy%20Buds2%20GraphicEQ.txt'));
      expect(AutoEq.buscar(todos, 'xm4').single.nombre, 'Sony WH-1000XM4');
      expect(AutoEq.buscar(todos, ''), isEmpty);

      AutoEq.bajar = (Uri _) async => 'GraphicEQ: 20 2.0; 100 1.5; 1000 0.0; 10000 -1.0; 20000 -2.0';
      final Correccion c = await AutoEq.correccion(buds.single);
      expect(c.nombre, 'Samsung Galaxy Buds2');
    });

    test('el volumen parejo baja lo fuerte y sube lo flojo, con limites', () {
      final ({double factor, double extraDb}) fuerte = VolumenParejo.correccion(-8);
      expect(fuerte.factor, closeTo(0.501, 0.01), reason: '6 dB por encima: a la mitad');
      expect(fuerte.extraDb, 0);

      final ({double factor, double extraDb}) floja = VolumenParejo.correccion(-20);
      expect(floja.factor, 1);
      expect(floja.extraDb, closeTo(6, 0.001), reason: 'lo flojo sube con el refuerzo');

      expect(VolumenParejo.correccion(10).factor, closeTo(0.178, 0.01), reason: 'como mucho baja 15 dB');
      expect(VolumenParejo.correccion(-60).extraDb, 9, reason: 'y como mucho sube 9');
    });

    test('sin medir, o apagado, el volumen parejo no toca nada', () async {
      final VolumenParejo v = VolumenParejo.instancia;
      expect(v.para('content://audio/1'), (factor: 1.0, extraDb: 0.0));

      final List<String> medidas = <String>[];
      VolumenParejo.medir = (String uri) async {
        medidas.add(uri);
        return -8;
      };
      v.pedirSiFalta('content://audio/1');
      expect(medidas, isEmpty, reason: 'hasta cargarse no mide nada');

      await v.cargar();
      v.pedirSiFalta('content://audio/1');
      v.pedirSiFalta('content://audio/1');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(medidas, <String>['content://audio/1'], reason: 'una sola vez cada una');
      expect(v.para('content://audio/1').factor, closeTo(0.501, 0.01));
      expect((await Catalogo.instancia.volumenes())['content://audio/1'], -8, reason: 'y se recuerda');

      await v.ponerActivo(false);
      expect(v.para('content://audio/1'), (factor: 1.0, extraDb: 0.0));
    });

    test('el enlace sale del nombre del archivo cuando el catalogo no lo sabe', () {
      expect(CopiaSeguridad.enlaceDelNombre('West Coast [iVZaUF4aMOY].mp3'),
          'https://www.youtube.com/watch?v=iVZaUF4aMOY');
      expect(CopiaSeguridad.enlaceDelNombre('Cicatrices - Mentira La Verdad [U3PUjIy6X_Q].mp3'),
          'https://www.youtube.com/watch?v=U3PUjIy6X_Q');
      expect(CopiaSeguridad.enlaceDelNombre('ROSÉ - messy [20974434211].mp3'), isNull,
          reason: 'solo numeros: es de SoundCloud');
      expect(CopiaSeguridad.enlaceDelNombre('Sin corchetes.mp3'), isNull);
    });

    test('una medida imposible no se usa, y las guardadas asi se borran', () async {
      await Catalogo.instancia.anotarVolumen('content://audio/1', 0);
      await Catalogo.instancia.anotarVolumen('content://audio/2', -9);
      final VolumenParejo v = VolumenParejo.instancia;
      await v.cargar();
      expect(v.lufsDe('content://audio/1'), isNull, reason: 'el 0,0 del FFmpeg roto');
      expect(v.lufsDe('content://audio/2'), -9);
      expect((await Catalogo.instancia.volumenes()).keys, <String>['content://audio/2']);

      VolumenParejo.medir = (String _) async => -0.5;
      v.pedirSiFalta('content://audio/3');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(v.lufsDe('content://audio/3'), isNull);
      expect(VolumenParejo.valida(-14), isTrue);
      expect(VolumenParejo.valida(0), isFalse);
      expect(VolumenParejo.valida(-70), isFalse);
    });

    test('la copia lleva canciones, enlaces, listas, catalogo y ajustes', () async {
      biblioteca = _conCanciones;
      await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=c1', audio: true, uri: 'content://audio/1');
      await Catalogo.instancia.anotarEscucha('content://audio/1');
      await Listas.instancia.crear('Fiesta');
      await Listas.instancia.anadir('Fiesta', 'content://audio/1');
      final SharedPreferences memoria = await SharedPreferences.getInstance();
      await memoria.setInt('fundido_segundos', 8);

      final Map<String, dynamic> copia = jsonDecode(await CopiaSeguridad.generar()) as Map<String, dynamic>;

      expect(copia['app'], 'Tumbao');
      final List<dynamic> canciones = copia['canciones'] as List<dynamic>;
      expect(canciones, hasLength(3));
      expect(canciones.first['url'], 'https://www.youtube.com/watch?v=c1');
      expect((copia['listas'] as Map<String, dynamic>)['Fiesta'], <String>['content://audio/1']);
      expect(((copia['catalogo'] as Map<String, dynamic>)['escuchas'] as List<dynamic>), hasLength(1));
      expect((copia['preferencias'] as Map<String, dynamic>)['fundido_segundos'], 8);
    });

    test('en otro telefono se reconoce por nombre y lo que falta se puede volver a bajar', () async {
      // Telefono viejo.
      biblioteca = _conCanciones;
      for (final String c in <String>['1', '2', '3']) {
        await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=c$c', audio: true, uri: 'content://audio/$c');
      }
      await Listas.instancia.crear('Fiesta');
      await Listas.instancia.anadirVarias('Fiesta', <String>['content://audio/1', 'content://audio/2', 'content://audio/3']);
      await Favoritas.instancia.alternar('content://audio/2');
      final SharedPreferences memoria = await SharedPreferences.getInstance();
      await memoria.setInt('fundido_segundos', 8);
      final String texto = await CopiaSeguridad.generar();

      // Telefono nuevo: otros URI y una cancion de menos.
      await Catalogo.instancia.usarEnMemoria();
      Listas.instancia.reiniciar();
      Favoritas.instancia.reiniciar();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      biblioteca = '{"ok":true,"elementos":['
          '{"nombre":"Corazon Partio [c1].mp3","tamano":100,"duracion":300,"audio":true,"uri":"content://audio/101"},'
          '{"nombre":"Bailando [c2].mp3","tamano":100,"duracion":100,"audio":true,"uri":"content://audio/102"}]}';

      final ResultadoRestauracion r = await CopiaSeguridad.restaurar(texto);

      expect(r.encontradas, 2);
      expect(r.faltantes.single.nombre, 'Amame [c3].mp3');
      expect(r.recuperables.single.url, 'https://www.youtube.com/watch?v=c3');
      expect(Listas.instancia.contenido('Fiesta'), <String>['content://audio/101', 'content://audio/102']);
      expect(Favoritas.instancia.contiene('content://audio/102'), isTrue);
      expect((await SharedPreferences.getInstance()).getInt('fundido_segundos'), 8);

      // Lo que faltaba se vuelve a bajar y entra en su lista.
      await CopiaSeguridad.bajarFaltantes(texto, r.faltantes);
      final MethodCall bajada = llamadas.lastWhere((MethodCall l) => l.method == 'descargar');
      expect((bajada.arguments as Map<dynamic, dynamic>)['url'], 'https://www.youtube.com/watch?v=c3');
      expect(Listas.instancia.contenido('Fiesta'), contains('content://audio/99'));
    });

    test('un archivo que no es una copia lo dice y no toca nada', () async {
      await expectLater(CopiaSeguridad.restaurar('{"hola":1}'), throwsFormatException);
      await expectLater(CopiaSeguridad.restaurar('esto no es json'), throwsFormatException);
    });

    test('la copia semanal solo se hace cuando toca', () async {
      biblioteca = _conCanciones;
      final DateTime hoy = DateTime(2026, 10, 6);
      expect(await CopiaSeguridad.siToca(ahora: hoy), isTrue, reason: 'nunca se hizo');
      expect(await CopiaSeguridad.siToca(ahora: hoy.add(const Duration(days: 2))), isFalse);
      expect(await CopiaSeguridad.siToca(ahora: hoy.add(const Duration(days: 8))), isTrue);
      await CopiaSeguridad.ponerAutomatica(false);
      expect(await CopiaSeguridad.siToca(ahora: hoy.add(const Duration(days: 30))), isFalse);
      expect(llamadas.where((MethodCall l) => l.method == 'guardarCopia'), hasLength(2));
    });

    test('seguir una lista: lo que ya tiene no se baja y lo nuevo si, a su lista', () async {
      const String url = 'https://www.youtube.com/playlist?list=PLx';
      String lista(List<String> ids) => '{"ok":true,"titulo":"Mi canal","resultados":['
          '${ids.map((String id) => '{"titulo":"Tema $id","autor":"","duracion":200,"url":"https://www.youtube.com/watch?v=$id","miniatura":""}').join(',')}]}';
      listas = <String, String>{url: lista(<String>['a1', 'a2'])};
      final Suscripciones s = Suscripciones.instancia;

      final Suscripcion sus = await s.seguir(url, audio: true, bajarLoQueHay: false);
      expect(sus.titulo, 'Mi canal');
      expect(sus.conocidas, hasLength(2));
      await expectLater(s.seguir(url, audio: true, bajarLoQueHay: false), throwsA(isA<ErrorNucleo>()));

      listas[url] = lista(<String>['a1', 'a2', 'a3']);
      expect(await s.revisar(forzar: true), 1);
      final MethodCall bajada = llamadas.lastWhere((MethodCall l) => l.method == 'descargar');
      expect((bajada.arguments as Map<dynamic, dynamic>)['url'], 'https://www.youtube.com/watch?v=a3');
      expect((bajada.arguments as Map<dynamic, dynamic>)['soloAudio'], isTrue);
      expect(Listas.instancia.contenido('Mi canal'), <String>['content://audio/99']);
      expect(s.todas.single.conocidas, contains('https://www.youtube.com/watch?v=a3'));

      expect(await s.revisar(forzar: true), 0, reason: 'ya no hay nada nuevo');
    });

    test('con datos moviles y solo wifi las listas esperan', () async {
      const String url = 'https://www.youtube.com/playlist?list=PLy';
      listas = <String, String>{url: '{"ok":true,"titulo":"Otra","resultados":[]}'};
      await Suscripciones.instancia.seguir(url, audio: true, bajarLoQueHay: false);
      redSinLimite = false;
      expect(await Suscripciones.instancia.revisar(), 0);
      expect(Suscripciones.instancia.ultimoAviso, contains('wifi'));
    });

    test('la mejor calidad: sin perdida primero, y nada que no sea mejor de verdad', () {
      const CalidadAudio youtube = CalidadAudio.tipicaDeYoutube;
      expect(MejorCalidad.esMejor(const CalidadAudio(codec: 'flac', bits: 16, hz: 44100), youtube), isTrue);
      expect(MejorCalidad.esMejor(const CalidadAudio(codec: 'mp3', kbps: 320), youtube), isTrue);
      expect(MejorCalidad.esMejor(const CalidadAudio(codec: 'aac', kbps: 160), youtube), isFalse,
          reason: 'AAC 160 suena casi igual que Opus 127');
      expect(MejorCalidad.puntos(const CalidadAudio(codec: 'flac', bits: 24, hz: 96000)),
          greaterThan(MejorCalidad.puntos(const CalidadAudio(codec: 'flac', bits: 16, hz: 44100))));
    });

    test('busca la misma cancion en las otras fuentes y ordena de mejor a peor', () async {
      final Elemento cancion = _biblioteca3.first; // Corazon Partio, 100 s
      String resultados(List<String> filas) => '{"ok":true,"resultados":[${filas.join(',')}]}';
      respuestas = <String, String>{
        'bandcamp': resultados(<String>[
          '{"titulo":"Corazon Partio","autor":"Alejandro","duracion":101,"url":"https://bc/1","miniatura":""}',
        ]),
        'audius': resultados(<String>[
          '{"titulo":"Corazon Partio (Radio)","autor":"x","duracion":99,"url":"https://au/1","miniatura":"",'
              '"calidad":{"codec":"mp3","kbps":320}}',
        ]),
        'soundcloud': resultados(<String>[
          '{"titulo":"Otra cancion","autor":"x","duracion":100,"url":"https://sc/1","miniatura":""}',
          '{"titulo":"Corazon Partio","autor":"x","duracion":240,"url":"https://sc/2","miniatura":""}',
        ]),
      };
      calidades = <String, String>{'https://bc/1': '{"ok":true,"codec":"flac","bits":16,"hz":44100}'};

      final List<Alternativa> opciones = await MejorCalidad.buscar(cancion, CalidadAudio.tipicaDeYoutube);

      expect(opciones.map((Alternativa a) => a.resultado.url), <String>['https://bc/1', 'https://au/1'],
          reason: 'otra cancion, o la misma con otra duracion, no cuentan');
      expect(opciones.first.fuente, Fuente.bandcamp);
      expect(opciones.first.calidad.sinPerdida, isTrue);
    });

    test('al cambiar de version, la nueva hereda listas, Me gusta y escuchas', () async {
      await Listas.instancia.crear('Fiesta');
      await Listas.instancia.anadirVarias('Fiesta', <String>['content://audio/1', 'content://audio/2']);
      await Favoritas.instancia.alternar('content://audio/1');
      await Catalogo.instancia.anotarEscucha('content://audio/1');

      await MejorCalidad.heredar('content://audio/1', 'content://audio/50');

      expect(Listas.instancia.contenido('Fiesta'), <String>['content://audio/50', 'content://audio/2'],
          reason: 'en el mismo sitio de la lista');
      expect(Favoritas.instancia.contiene('content://audio/50'), isTrue);
      expect(await Catalogo.instancia.vecesEscuchada('content://audio/50'), 1);
    });

    test('el videoclip: el oficial, nunca la letra, el directo ni algo que dure el doble', () {
      final Elemento cancion = _biblioteca3[1]; // Bailando, 100 s
      Resultado r(String titulo, double duracion) =>
          Resultado(titulo: titulo, autor: '', duracion: duracion, url: 'https://yt/$titulo');
      expect(
        Videoclip.elegir(<Resultado>[
          r('Bailando (Lyric Video)', 100),
          r('Bailando - En Vivo', 110),
          r('Bailando', 1000),
          r('Bailando (Official Video)', 130),
          r('Bailando', 105),
        ], cancion)?.titulo,
        'Bailando (Official Video)',
      );
      expect(Videoclip.elegir(<Resultado>[r('Otra cosa', 100)], cancion), isNull);
    });

    test('el videoclip sale del canal del artista y no de un directo subido por otro', () {
      // Lo que devolvio YouTube de verdad al buscar «Warriors» desde el telefono.
      const Elemento warriors = Elemento(
        nombre: 'Nicky Romero vs. Volt & State - Warriors [TDGC2VlRbRY].mp3',
        uri: 'content://audio/196',
        duracion: 178,
        tamano: 1,
        audio: true,
      );
      Resultado r(String autor, String titulo, double duracion) =>
          Resultado(titulo: titulo, autor: autor, duracion: duracion, url: 'https://yt/$titulo');
      final List<Resultado> hallados = <Resultado>[
        r('Protocol Recordings', 'Nicky Romero vs. Volt & State - Warriors (Official Lyric Video)', 179),
        r('Miguel Cahuana', 'Nicky Romero vs. Volt & State - Warriors (Live Tomorrowland 2015)', 208),
        r('EDM Latest', 'Nicky Romero vs. Volt & State - Warriors (Tomorrowland 2014)', 196),
        r('Rui Santos', 'Nicky Romero vs. Volt & State - Warriors @ UMF 2015', 316),
        r('Happy Music', 'Nicky Romero vs Volt & State - Warriors (Radio Edit)', 189),
      ];
      expect(Videoclip.elegir(hallados, warriors), isNull,
          reason: 'no hay videoclip oficial: se dice, no se ensenia un festival');

      const Elemento westCoast = Elemento(
        nombre: 'OneRepublic - West Coast [iVZaUF4aMOY].mp3',
        uri: 'content://audio/197',
        duracion: 194,
        tamano: 1,
        audio: true,
      );
      expect(
        Videoclip.elegir(<Resultado>[
          r('OneRepublic', 'OneRepublic - West Coast (Live From The Today Show)', 195),
          r('Luis Mihajlow 1', 'OneRepublic - West Coast | Sub. Español + Lyrics', 202),
          r('OneRepublic', 'OneRepublic - West Coast (Official Music Video)', 202),
        ], westCoast)?.titulo,
        'OneRepublic - West Coast (Official Music Video)',
      );
      expect(Videoclip.delArtista('ShakiraVEVO', 'Shakira'), isTrue);
      expect(Videoclip.delArtista('EDM Latest', 'Nicky Romero'), isFalse);
    });

    testWidgets('los ajustes salen desde Inicio con todo lo nuevo', (WidgetTester tester) async {
      await abrirInicio(tester);
      await tester.tap(find.byTooltip('Ajustes'));
      await tester.pumpAndSettle();

      expect(find.text('Volumen parejo'), findsOneWidget);
      expect(find.text('Saltar silencios'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Ahorrar datos al bajar'), 300);
      expect(find.text('DESCARGAS'), findsOneWidget);
      expect(CalidadConDatos.instancia.ahorrar, isFalse, reason: 'de fabrica se baja siempre lo mejor');
      await tester.tap(find.text('Ahorrar datos al bajar'));
      await tester.pump();
      expect(CalidadConDatos.instancia.ahorrar, isTrue);
      await tester.scrollUntilVisible(find.text('LISTAS QUE SIGUES'), 300);
      expect(find.text('LISTAS QUE SIGUES'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Tumbao 2.0.0'), 300);
      expect(find.text('COPIA DE SEGURIDAD'), findsOneWidget);
      expect(find.text('Hacer copia ahora'), findsOneWidget);
    });

    test('hacer la copia la guarda en Descargas y apunta cuando', () async {
      biblioteca = _conCanciones;
      expect(await CopiaSeguridad.ultima(), isNull);
      final String ruta = await CopiaSeguridad.guardar();
      expect(ruta, 'Descargas/Tumbao/tumbao-copia.json');
      final MethodCall guardada = llamadas.lastWhere((MethodCall l) => l.method == 'guardarCopia');
      expect((guardada.arguments as Map<dynamic, dynamic>)['nombre'], 'tumbao-copia.json');
      expect(jsonDecode('${(guardada.arguments as Map<dynamic, dynamic>)['contenido']}')['app'], 'Tumbao');
      expect(await CopiaSeguridad.ultima(), isNotNull);
    });

    test('una cancion sustituida ocupa el mismo sitio en todas las listas', () async {
      await Listas.instancia.crear('A');
      await Listas.instancia.anadirVarias('A', <String>['x', 'y', 'z']);
      await Listas.instancia.crear('B');
      await Listas.instancia.anadirVarias('B', <String>['y', 'n']);
      await Listas.instancia.sustituir('y', 'n');
      expect(Listas.instancia.contenido('A'), <String>['x', 'n', 'z']);
      expect(Listas.instancia.contenido('B'), <String>['n'], reason: 'sin repetirla');
    });
  });

  group('que es lo escrito', () {
    test('nada, texto o enlace', () {
      expect(Entrada.de('   ').tipo, TipoEntrada.vacia);
      expect(Entrada.de(' bad bunny ').tipo, TipoEntrada.busqueda);
      expect(Entrada.de(' bad bunny ').texto, 'bad bunny');
      expect(Entrada.de('https://www.youtube.com/watch?v=abc').tipo, TipoEntrada.enlace);
    });

    test('un enlace sin https tambien vale, si lleva ruta', () {
      final Entrada e = Entrada.de('youtu.be/abc');
      expect(e.tipo, TipoEntrada.enlace);
      expect(e.url, 'https://youtu.be/abc');
      // Sin ruta es mas probable que sea un titulo con un punto.
      expect(Entrada.de('Mr.Brightside').tipo, TipoEntrada.busqueda);
    });

    test('del texto que acompana a un enlace se saca el enlace', () {
      final Entrada e = Entrada.de('Mira este video: https://vm.tiktok.com/ZM123/.');
      expect(e.tipo, TipoEntrada.enlace);
      expect(e.url, 'https://vm.tiktok.com/ZM123/');
      expect(e.sitio, 'TikTok');
    });

    test('lista, video dentro de lista y mezclas', () {
      expect(Entrada.de('https://www.youtube.com/playlist?list=PL1').tipo, TipoEntrada.lista);
      final Entrada video = Entrada.de('https://www.youtube.com/watch?v=abc&list=PL1');
      expect(video.tipo, TipoEntrada.enlace);
      expect(video.listaAparte, 'https://www.youtube.com/playlist?list=PL1');
      // Las mezclas de YouTube no acaban nunca y no son la lista de nadie.
      expect(Entrada.de('https://youtu.be/abc?list=RDabc').listaAparte, isEmpty);
    });

    test('lo que parece un enlace pero no se puede abrir', () {
      expect(Entrada.de('https//youtube.com/watch?v=abc').tipo, TipoEntrada.enlaceRoto);
      expect(Entrada.de('https://youtube').tipo, TipoEntrada.enlaceRoto);
    });

    test('el sitio se dice como lo diria una persona', () {
      expect(Entrada.sitioDe('music.youtube.com'), 'YouTube Music');
      expect(Entrada.sitioDe('m.youtube.com'), 'YouTube');
      expect(Entrada.sitioDe('vm.tiktok.com'), 'TikTok');
      expect(Entrada.sitioDe('www.ejemplo.pe'), 'ejemplo.pe');
    });
  });

  test('el resumen dice que va a salir sin abrir las opciones', () {
    const Ajustes base = Ajustes(url: '');
    expect(resumenDescarga(base.copiar(soloAudio: true)), 'ORIGINAL · sin reconvertir');
    expect(resumenDescarga(base.copiar(soloAudio: true, formatoAudio: 'mp3')), 'MP3 · 192 kb/s');
    expect(resumenDescarga(base.copiar(soloAudio: true, formatoAudio: 'flac')),
        'FLAC · sin perdida');
    expect(resumenDescarga(base.copiar(calidad: 0)), 'MP4 · la mejor calidad');
    expect(resumenDescarga(base.copiar(calidad: 1080, fragmento: '1:00-2:00')),
        'MP4 · hasta 1080p · solo un trozo');
  });

  test('la velocidad pasa por todos sus valores y vuelve al principio', () {
    final List<double> vistas = <double>[];
    double actual = EstadoReproductor.velocidades.first;

    for (int i = 0; i < EstadoReproductor.velocidades.length; i++) {
      actual = EstadoReproductor.siguienteVelocidad(actual);
      vistas.add(actual);
    }

    expect(vistas.toSet(), EstadoReproductor.velocidades.toSet());
    expect(actual, EstadoReproductor.velocidades.first,
        reason: 'una vuelta entera lo deja como estaba');
  });

  test('una velocidad rara vuelve a la primera', () {
    expect(EstadoReproductor.siguienteVelocidad(3.7), EstadoReproductor.velocidades.first);
  });

  // --- Por artista ---------------------------------------------------------

  test('las canciones se agrupan por quien las canta', () {
    final List<Elemento> pistas = <Elemento>[
      pistaDe('Soda Stereo - De Musica Ligera [x1].mp3', 'content://audio/1'),
      pistaDe('Grupo 5 - Motor y Motivo [x2].mp3', 'content://audio/2'),
      pistaDe('Soda Stereo - Persiana Americana [x3].mp3', 'content://audio/3'),
      pistaDe('Un tema sin guion [x4].mp3', 'content://audio/4'),
    ];

    final Map<String, List<Elemento>> grupos = Artistas.agrupar(pistas);

    // Alfabetico, y el cajon de sastre al final.
    expect(grupos.keys.toList(), <String>['Grupo 5', 'Soda Stereo', Artistas.sinNombre]);
    expect(grupos['Soda Stereo']!.length, 2);
    expect(grupos[Artistas.sinNombre]!.single.uri, 'content://audio/4');
  });

  test('el artista se ordena sin que las tildes lo manden al final', () {
    final List<Elemento> pistas = <Elemento>[
      pistaDe('Zoe - Labios Rotos [x1].mp3', 'content://audio/1'),
      pistaDe('Ángeles Azules - Nunca Es Suficiente [x2].mp3', 'content://audio/2'),
    ];

    expect(Artistas.agrupar(pistas).keys.first, 'Ángeles Azules');
  });

  testWidgets('la biblioteca tiene una pestania de artistas',
      (WidgetTester tester) async {
    biblioteca = _conCanciones;
    await abrirBiblioteca(tester);

    expect(find.widgetWithText(ChoiceChip, 'Artistas'), findsOneWidget);
  });

  // --- Editar etiquetas ----------------------------------------------------

  /// Abre el dialogo de etiquetas sobre una pista suelta.
  Future<void> abrirEtiquetas(WidgetTester tester, Elemento pista) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => editarEtiquetas(context, pista),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
  }

  testWidgets('el dialogo llega con el artista y el titulo ya puestos',
      (WidgetTester tester) async {
    await abrirEtiquetas(
      tester,
      pistaDe('Soda Stereo - De Musica Ligera [T_Fk].mp3', 'content://audio/1'),
    );

    expect(find.widgetWithText(TextField, 'Soda Stereo'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'De Musica Ligera'), findsOneWidget);
  });

  testWidgets('un nombre sin guion deja el artista vacio',
      (WidgetTester tester) async {
    await abrirEtiquetas(
      tester,
      pistaDe('Un tema suelto [x].mp3', 'content://audio/1'),
    );

    expect(find.widgetWithText(TextField, 'Un tema suelto'), findsOneWidget);
    // El campo del artista existe, pero vacio: no se inventa nada.
    expect(find.widgetWithText(TextField, 'Artista'), findsOneWidget);
  });

  testWidgets('sin titulo no se deja guardar', (WidgetTester tester) async {
    await abrirEtiquetas(
      tester,
      pistaDe('Artista - Tema [x].mp3', 'content://audio/1'),
    );

    final Finder guardar = find.widgetWithText(FilledButton, 'Guardar');
    expect(tester.widget<FilledButton>(guardar).onPressed, isNotNull);

    await tester.enterText(find.widgetWithText(TextField, 'Tema'), '   ');
    await tester.pumpAndSettle();

    expect(tester.widget<FilledButton>(guardar).onPressed, isNull);
  });

  testWidgets('guardar manda al nucleo lo escrito', (WidgetTester tester) async {
    await abrirEtiquetas(
      tester,
      pistaDe('Mal escrito [x].mp3', 'content://audio/1'),
    );

    await tester.enterText(find.widgetWithText(TextField, 'Artista'), 'Soda Stereo');
    await tester.enterText(find.widgetWithText(TextField, 'Mal escrito'), 'De Musica Ligera');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Guardar'));
    await tester.pumpAndSettle();

    final MethodCall envio =
        llamadas.lastWhere((MethodCall c) => c.method == 'etiquetar');
    expect(envio.arguments['uri'], 'content://audio/1');
    expect(envio.arguments['artista'], 'Soda Stereo');
    expect(envio.arguments['titulo'], 'De Musica Ligera');
  });

  testWidgets('editar etiquetas se ofrece en las canciones y no en los videos',
      (WidgetTester tester) async {
    biblioteca = '{"ok":true,"elementos":['
        '{"nombre":"Una [c1].mp3","tamano":100,"duracion":100,"audio":true,"uri":"content://audio/1"},'
        '{"nombre":"Un video [c2].mp4","tamano":100,"duracion":100,"audio":false,"uri":"content://video/1"}]}';
    await abrirBiblioteca(tester);

    await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('Editar etiquetas'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Videos'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Videos'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('Editar etiquetas'), findsNothing);
  });

  testWidgets('una cancion se pone como tono, y si falta permiso se explica',
      (WidgetTester tester) async {
    biblioteca = '{"ok":true,"elementos":['
        '{"nombre":"Soda Stereo - Persiana Americana [c1].mp3","tamano":100,"duracion":100,'
        '"audio":true,"uri":"content://audio/1"}]}';
    await abrirBiblioteca(tester);

    await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Poner como tono'));
    await tester.pumpAndSettle();

    final MethodCall tono = llamadas.lastWhere((MethodCall c) => c.method == 'ponerTono');
    expect(tono.arguments['uri'], 'content://audio/1');
    expect(find.textContaining('suena ahora al llamarte'), findsOneWidget);
  });

  testWidgets('la radio sale del menu de la cancion', (WidgetTester tester) async {
    biblioteca = '{"ok":true,"elementos":['
        '{"nombre":"Soda Stereo - Persiana Americana [c1].mp3","tamano":100,"duracion":100,'
        '"audio":true,"uri":"content://audio/1"},'
        '{"nombre":"Soda Stereo - Musica Ligera [c2].mp3","tamano":100,"duracion":100,'
        '"audio":true,"uri":"content://audio/2"}]}';
    await abrirBiblioteca(tester);

    await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('Radio de esta cancion'), findsOneWidget);
  });

  // --- El detalle del motor -----------------------------------------------

  testWidgets('sin detalle no se ofrece nada', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: DetalleMotor(lineas: <String>[])),
    ));

    expect(find.text('Ver detalle tecnico'), findsNothing);
  });

  testWidgets('el detalle se ofrece plegado y se abre al tocarlo',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: DetalleMotor(lineas: <String>['primera linea', 'segunda linea']),
      ),
    ));

    expect(find.text('Ver detalle tecnico'), findsOneWidget);
    expect(find.textContaining('segunda linea'), findsNothing);

    await tester.tap(find.text('Ver detalle tecnico'));
    await tester.pumpAndSettle();

    expect(find.textContaining('segunda linea'), findsOneWidget);
  });

  testWidgets('de un registro largo se ensenia solo el final',
      (WidgetTester tester) async {
    // Las primeras lineas son el arranque del motor; lo que explica el fallo
    // esta siempre al final.
    final List<String> muchas = <String>[
      for (int i = 0; i < 200; i++) 'linea $i',
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: DetalleMotor(lineas: muchas)),
    ));
    await tester.tap(find.text('Ver detalle tecnico'));
    await tester.pumpAndSettle();

    expect(find.textContaining('linea 199'), findsOneWidget);
    expect(find.textContaining('linea 0\n'), findsNothing);
  });

  test('el volcado de parametros no cuenta como detalle', () {
    // Es una sola linea de miles de caracteres: si se deja, llena la pantalla
    // y empuja fuera de la vista el error, que es lo unico que se venia a leer.
    final List<String> crudo = <String>[
      '[debug] Encodings: locale utf-8, fs utf-8',
      '[debug] yt-dlp version stable@2026.08.19',
      "[debug] params: {'paths': {'home': '/algo'}, 'format': 'bv*'}",
      '[TikTok] 768: Downloading webpage',
      'ERROR: [TikTok] 768: Unexpected response from webpage request',
    ];

    final List<String> limpio = DetalleMotor.limpiar(crudo);

    expect(limpio, <String>[
      '[debug] yt-dlp version stable@2026.08.19',
      '[TikTok] 768: Downloading webpage',
      'ERROR: [TikTok] 768: Unexpected response from webpage request',
    ]);
  });

  testWidgets('tras filtrar el ruido, el error queda a la vista',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: DetalleMotor(lineas: <String>[
          "[debug] params: {'mucho': 'texto'}",
          'ERROR: lo que de verdad paso',
        ]),
      ),
    ));
    await tester.tap(find.text('Ver detalle tecnico'));
    await tester.pumpAndSettle();

    expect(find.textContaining('lo que de verdad paso'), findsOneWidget);
    expect(find.textContaining('mucho'), findsNothing);
  });

  // --- De donde se busca ---------------------------------------------------

  testWidgets('el buscador ofrece las tres fuentes', (WidgetTester tester) async {
    await abrir(tester);

    expect(find.widgetWithText(ChoiceChip, 'YouTube'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'SoundCloud'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Archive'), findsOneWidget);
  });

  testWidgets('la fuente elegida viaja al nucleo', (WidgetTester tester) async {
    await abrir(tester);

    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'SoundCloud'));

    await tester.tap(find.widgetWithText(ChoiceChip, 'SoundCloud'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'algo');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    final MethodCall envio = llamadas.lastWhere((MethodCall c) => c.method == 'buscar');
    expect(envio.arguments['fuente'], 'soundcloud');
  });

  testWidgets('por defecto se busca en todas a la vez', (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField).first, 'algo');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    final Set<Object?> donde = llamadas
        .where((MethodCall c) => c.method == 'buscar')
        .map((MethodCall c) => (c.arguments as Map<dynamic, dynamic>)['fuente'])
        .toSet();
    // Los podcasts no: se buscan a proposito, no mezclados con canciones.
    expect(donde, <String>{
      'youtube',
      'ytmusic',
      'soundcloud',
      'audius',
      'bandcamp',
      'archive',
      'jamendo',
      'commons',
      'ccmixter',
      'hearthis',
    });
  });

  testWidgets('el buscador ofrece las fuentes nuevas', (WidgetTester tester) async {
    await abrir(tester);

    expect(find.widgetWithText(ChoiceChip, 'YouTube Music'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Commons'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'ccMixter'), findsOneWidget);
  });

  testWidgets('el Archive dice los 24 bits ya al buscar', (WidgetTester tester) async {
    // El nucleo lo sabe por el formato «24bit Flac» de la ficha.
    respuestas['archive'] = '{"ok":true,"resultados":[{"titulo":"Goldberg","autor":"Ishizaka",'
        '"duracion":0,"url":"https://archive.org/details/goldberg","miniatura":"",'
        '"calidad":{"codec":"flac","kbps":null,"hz":null,"bits":24,"sinPerdida":true}}]}';
    await abrir(tester);
    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Archive'));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Archive'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'goldberg');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('HI-RES · FLAC · 24 bits'), findsOneWidget);
  });

  testWidgets('YouTube Music se ordena como YouTube y se comprueba igual',
      (WidgetTester tester) async {
    respuestas['ytmusic'] = '{"ok":true,"resultados":[{"titulo":"Cancion uno","autor":"Autor",'
        '"duracion":254,"url":"https://music.youtube.com/watch?v=uno","miniatura":""}]}';
    await abrir(tester);
    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'YouTube Music'));
    await tester.tap(find.widgetWithText(ChoiceChip, 'YouTube Music'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'cancion uno');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    // Es el mismo YouTube: se mira el primero para saber que se deja bajar.
    expect(
      llamadas.where((MethodCall c) => c.method == 'calidad').map(
            (MethodCall c) => (c.arguments as Map<dynamic, dynamic>)['url'],
          ),
      contains('https://music.youtube.com/watch?v=uno'),
    );
    expect(find.text('Cancion uno'), findsOneWidget);
  });

  /// La altura en pantalla de la tarjeta de una fuente, para ver el orden.
  double alturaDe(WidgetTester tester, String fuente) => tester
      .getTopLeft(find.descendant(of: find.byType(ListView), matching: find.text(fuente)).first)
      .dy;

  testWidgets('en todas sale una sola lista, de la mejor calidad a la peor',
      (WidgetTester tester) async {
    // Lo medido de verdad: Audius da el original en WAV cuando el artista lo
    // deja; SoundCloud sin DRM, AAC 160; YouTube, Opus ~127.
    // La misma cancion que la de YouTube (artista y duracion), en cada fuente.
    respuestas['audius'] = '{"ok":true,"resultados":[{"titulo":"Cancion uno","autor":"Autor",'
        '"duracion":254,"url":"https://audius.co/grupo/cancion-uno","miniatura":"",'
        '"calidad":{"codec":"wav","kbps":null,"hz":null,"sinPerdida":true}}]}';
    respuestas['soundcloud'] = '{"ok":true,"resultados":['
        '{"titulo":"Cancion uno","autor":"Autor","duracion":254,'
        '"url":"https://soundcloud.com/grupo/cancion-uno","miniatura":""}]}';
    calidades['https://soundcloud.com/grupo/cancion-uno'] =
        '{"ok":true,"codec":"aac","kbps":160.0,"hz":44100,"sinPerdida":false}';
    comoElTelefono(tester);
    await abrir(tester);

    await tester.enterText(find.byType(TextField), 'cancion uno');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    // Sin grupos por fuente: cada tarjeta dice de donde es.
    expect(find.text('YOUTUBE'), findsNothing);
    expect(find.text('MEJOR CALIDAD'), findsOneWidget);
    expect(find.text('SIN PERDIDA · WAV'), findsOneWidget);
    expect(alturaDe(tester, 'Audius'), lessThan(alturaDe(tester, 'SoundCloud')));
    expect(alturaDe(tester, 'SoundCloud'), lessThan(alturaDe(tester, 'YouTube')));
  });

  testWidgets('con un trozo de la letra encuentra la cancion y la trae en mejor calidad',
      (WidgetTester tester) async {
    respuestas = <String, String>{
      // YouTube entiende la letra: su primer resultado es la cancion.
      'ytmusic': '{"ok":true,"resultados":[{"titulo":"Cancion Real","autor":"Grupo","duracion":200,'
          '"url":"https://music.youtube.com/watch?v=real","miniatura":""}]}',
      'youtube': '{"ok":true,"resultados":[{"titulo":"Grupo - Cancion Real (Video Oficial)",'
          '"autor":"GrupoVEVO","duracion":230,"url":"https://www.youtube.com/watch?v=real","miniatura":""}]}',
      // Las demas solo ven palabras: sin perdida, pero otra cancion.
      'audius': '{"ok":true,"resultados":[{"titulo":"Te Busque Toda La Noche Remix","autor":"Alguien",'
          '"duracion":180,"url":"https://audius.co/x/otra","miniatura":"",'
          '"calidad":{"codec":"wav","sinPerdida":true}}]}',
      // Preguntadas por el titulo de verdad, si la tienen.
      'audius|Grupo Cancion Real': '{"ok":true,"resultados":[{"titulo":"Cancion Real","autor":"Grupo",'
          '"duracion":201,"url":"https://audius.co/grupo/real","miniatura":"",'
          '"calidad":{"codec":"wav","sinPerdida":true}}]}',
    };
    comoElTelefono(tester);
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'te busque toda la noche');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(
      llamadas.where((MethodCall c) => c.method == 'buscar').map((MethodCall c) =>
          '${(c.arguments as Map<dynamic, dynamic>)['fuente']}|${(c.arguments as Map<dynamic, dynamic>)['texto']}'),
      contains('audius|Grupo Cancion Real'),
      reason: 'despues de saber que cancion es, se busca por su nombre',
    );
    expect(find.textContaining('Parece que buscas «Cancion Real» de Grupo'), findsOneWidget);
    expect(find.text('MEJOR CALIDAD'), findsOneWidget);
    expect(find.text('Te Busque Toda La Noche Remix'), findsNothing, reason: 'la otra va plegada');
    expect(alturaDe(tester, 'Audius'), lessThan(alturaDe(tester, 'YouTube Music')),
        reason: 'la misma cancion en sin perdida, arriba');
    expect(alturaDe(tester, 'YouTube Music'), lessThan(alturaDe(tester, 'YouTube')));
  });

  testWidgets('lo que tiene DRM se dice antes de intentarlo y se va al final',
      (WidgetTester tester) async {
    respuestas['soundcloud'] = '{"ok":true,"resultados":['
        '{"titulo":"Cancion uno","autor":"Sello","duracion":180,'
        '"url":"https://soundcloud.com/sello/cancion-uno","miniatura":""}]}';
    calidades['https://soundcloud.com/sello/cancion-uno'] =
        '{"ok":false,"error":"Esa pista esta protegida por su sello y no se puede descargar."}';
    comoElTelefono(tester);
    await abrir(tester);

    await tester.enterText(find.byType(TextField), 'cancion uno');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    await tester.dragUntilVisible(
      find.text('Protegida: no se puede bajar'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    expect(find.text('Protegida: no se puede bajar'), findsOneWidget);
    // La mejor es la que si se puede bajar, aunque sea de menos bitrate.
    expect(alturaDe(tester, 'YouTube'), lessThan(alturaDe(tester, 'SoundCloud')));
  });

  testWidgets('un origen sin perdida elige FLAC solo al descargar', (WidgetTester tester) async {
    respuestas['audius'] = '{"ok":true,"resultados":[{"titulo":"Cancion uno","autor":"Grupo",'
        '"duracion":180,"url":"https://audius.co/grupo/cancion-uno","miniatura":"",'
        '"calidad":{"codec":"wav","sinPerdida":true}}]}';
    respuestas.remove('youtube');
    comoElTelefono(tester);
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion uno');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancion uno'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Elegido FLAC'), findsOneWidget);
    expect(find.text('FLAC · sin perdida'), findsOneWidget, reason: 'el resumen de Musica');
  });

  testWidgets('una fuente que no responde no tapa lo que dieron las demas',
      (WidgetTester tester) async {
    respuestas['soundcloud'] = '{"ok":false,"error":"sin conexion"}';
    await abrir(tester);

    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('Cancion uno'), findsOneWidget);
    expect(find.text('SoundCloud no respondio: sin conexion'), findsOneWidget);
  });

  testWidgets('repetir una busqueda no vuelve a preguntar', (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'otra cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    final int antes = llamadas.where((MethodCall c) => c.method == 'buscar').length;

    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(llamadas.where((MethodCall c) => c.method == 'buscar').length, antes);
  });

  testWidgets('la hoja dice con que calidad llega y aconseja el formato',
      (WidgetTester tester) async {
    comoElTelefono(tester);
    await abrir(tester);
    await tester.enterText(find.byType(TextField), 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancion uno'));
    await tester.pumpAndSettle();

    expect(find.text('Llega en  '), findsOneWidget);

    // Pedir FLAC de algo que llego comprimido no lo mejora: se avisa.
    await tester.tap(find.text('Mas opciones'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('FLAC'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Aplicar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('sonara igual'), findsOneWidget);

    // Lo que propone es el original tal cual, no reconvertirlo a MP3.
    await tester.tap(find.text('Usar Original'));
    await tester.pumpAndSettle();
    expect(find.textContaining('sonara igual'), findsNothing);
    expect(find.text('ORIGINAL · sin reconvertir'), findsOneWidget);
  });

  testWidgets('cambiar de fuente limpia lo encontrado en la anterior',
      (WidgetTester tester) async {
    await abrir(tester);
    await tester.enterText(find.byType(TextField).first, 'cancion');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Cancion uno'), findsOneWidget);

    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Archive'));

    await tester.tap(find.widgetWithText(ChoiceChip, 'Archive'));
    await tester.pumpAndSettle();

    expect(find.text('Cancion uno'), findsNothing);
  });

  test('solo el Archive y los podcasts devuelven grabaciones enteras', () {
    // Sus resultados son conciertos: se abren como lista, no se bajan de una
    // pieza. Espeja FUENTES_DE_LISTAS del nucleo.
    expect(Fuente.archive.daListas, isTrue);
    expect(Fuente.youtube.daListas, isFalse);
    expect(Fuente.soundcloud.daListas, isFalse);
    expect(Fuente.jamendo.daListas, isFalse);
    // Un podcast es el programa: sus episodios se eligen al abrirlo.
    expect(Fuente.podcasts.daListas, isTrue);
    expect(Fuente.hearthis.daListas, isFalse);
  });

  test('Jamendo se busca con las demas y entra en la mejor calidad', () {
    // Espeja FUENTES del nucleo: si falta aqui, buscar en todas no la pregunta.
    expect(Fuente.reales, contains(Fuente.jamendo));
    expect(MejorCalidad.fuentes, contains(Fuente.jamendo));
  });

  test('YouTube Music, Commons y ccMixter se buscan con las demas', () {
    // Espeja FUENTES del nucleo, con las mismas claves.
    for (final Fuente f in <Fuente>[Fuente.ytmusic, Fuente.commons, Fuente.ccmixter]) {
      expect(Fuente.reales, contains(f));
      expect(Fuente.deMusica, contains(f));
      expect(f.daListas, isFalse, reason: 'cada resultado es una cancion suelta');
    }
    expect(<String>[Fuente.ytmusic.clave, Fuente.commons.clave, Fuente.ccmixter.clave],
        <String>['ytmusic', 'commons', 'ccmixter']);
    // Commons y ccMixter pueden sonar mejor que lo que hay; YouTube Music, nunca.
    expect(MejorCalidad.fuentes, containsAll(<Fuente>[Fuente.commons, Fuente.ccmixter]));
    expect(MejorCalidad.fuentes, isNot(contains(Fuente.ytmusic)));
    // Un resultado del Archive es un disco entero: nunca «la misma cancion».
    expect(MejorCalidad.fuentes.where((Fuente f) => f.daListas), isEmpty);
    // A igual calidad gana el orden: la version limpia antes que el videoclip.
    expect(Fuente.reales.indexOf(Fuente.ytmusic), lessThan(Fuente.reales.indexOf(Fuente.youtube)));
  });

  testWidgets('tocar un concierto del Archive trae sus pistas',
      (WidgetTester tester) async {
    respuestas['archive'] = _busqueda;
    await abrir(tester);
    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'Archive'));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Archive'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'grateful dead');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancion uno'));
    await tester.pumpAndSettle();

    // No se baja de una pieza: se piden sus pistas.
    expect(llamadas.any((MethodCall c) => c.method == 'importarLista'), isTrue);
    expect(find.text('¿Como lo quieres?'), findsNothing);
  });

  // --- El color sale de la portada ----------------------------------------

  testWidgets('sin portada se usa la paleta del tema', (WidgetTester tester) async {
    // El canal de prueba responde con una portada vacia.
    final ColorScheme colores = await Paleta.de('content://audio/1');

    expect(colores, Paleta.neutra);
  });

  testWidgets('la paleta no se recalcula en cada reconstruccion',
      (WidgetTester tester) async {
    // Sacar los colores de una imagen cuesta, y la pantalla se redibuja cada
    // segundo mientras suena.
    await Paleta.de('content://audio/1');
    final int tras = llamadas.where((MethodCall c) => c.method == 'caratula').length;

    await Paleta.de('content://audio/1');
    await Paleta.de('content://audio/1');

    expect(llamadas.where((MethodCall c) => c.method == 'caratula').length, tras);
    expect(Paleta.guardada('content://audio/1'), isNotNull);
  });

  testWidgets('olvidar una pista tira su paleta', (WidgetTester tester) async {
    await Paleta.de('content://audio/1');
    expect(Paleta.guardada('content://audio/1'), isNotNull);

    Paleta.olvidar('content://audio/1');

    expect(Paleta.guardada('content://audio/1'), isNull);
  });

  testWidgets('la paleta viste lo que tiene debajo', (WidgetTester tester) async {
    late ColorScheme visto;
    await tester.pumpWidget(MaterialApp(
      home: ConPaletaDe(
        uri: 'content://audio/1',
        hijo: Builder(
          builder: (BuildContext context) {
            visto = Theme.of(context).colorScheme;
            return const SizedBox.shrink();
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(visto, Paleta.neutra);
  });

  // --- La marca: azul y negro ---------------------------------------------

  test('el esquema de la marca es neutro: el color lo ponen las portadas', () {
    // fromSeed tine los roles que no se fijan, aunque la semilla sea blanca.
    // Todo rol tiene que ser gris; solo el rojo del error va aparte.
    final ColorScheme e = Tema.esquema;
    final Map<String, Color> roles = <String, Color>{
      'primary': e.primary,
      'onPrimary': e.onPrimary,
      'primaryContainer': e.primaryContainer,
      'onPrimaryContainer': e.onPrimaryContainer,
      'primaryFixed': e.primaryFixed,
      'primaryFixedDim': e.primaryFixedDim,
      'secondary': e.secondary,
      'secondaryContainer': e.secondaryContainer,
      'onSecondaryContainer': e.onSecondaryContainer,
      'secondaryFixed': e.secondaryFixed,
      'tertiary': e.tertiary,
      'tertiaryContainer': e.tertiaryContainer,
      'onTertiaryContainer': e.onTertiaryContainer,
      'tertiaryFixed': e.tertiaryFixed,
      'tertiaryFixedDim': e.tertiaryFixedDim,
      'onTertiaryFixed': e.onTertiaryFixed,
      'onTertiaryFixedVariant': e.onTertiaryFixedVariant,
      'surface': e.surface,
      'surfaceBright': e.surfaceBright,
      'surfaceContainer': e.surfaceContainer,
      'surfaceContainerHigh': e.surfaceContainerHigh,
      'surfaceContainerHighest': e.surfaceContainerHighest,
      'onSurface': e.onSurface,
      'onSurfaceVariant': e.onSurfaceVariant,
      'outline': e.outline,
      'outlineVariant': e.outlineVariant,
      'inverseSurface': e.inverseSurface,
      'inversePrimary': e.inversePrimary,
    };
    roles.forEach((String rol, Color color) {
      final double saturacion = HSLColor.fromColor(color).saturation;
      expect(saturacion, lessThanOrEqualTo(0.12), reason: '$rol sale con saturacion $saturacion');
    });
    expect(Paleta.neutra, same(Tema.esquema));
  });

  test('el texto y los acentos se leen en todas las superficies', () {
    double contraste(Color a, Color b) {
      final double la = a.computeLuminance();
      final double lb = b.computeLuminance();
      return (max(la, lb) + 0.05) / (min(la, lb) + 0.05);
    }

    const List<Color> superficies = <Color>[
      Tema.fondo,
      Tema.superficie,
      Tema.superficieAlta,
      Tema.superficieMaxima,
    ];
    for (final Color fondo in superficies) {
      // 4,5:1 es el minimo de WCAG para texto normal.
      expect(contraste(Tema.acento, fondo), greaterThanOrEqualTo(4.5));
      expect(contraste(Tema.textoTenue, fondo), greaterThanOrEqualTo(4.5));
      expect(contraste(Tema.textoSecundario, fondo), greaterThanOrEqualTo(4.5));
      expect(contraste(Tema.peligro, fondo), greaterThanOrEqualTo(4.5));
    }
    // Encima del acento, del degradado y de los estados va la tinta, nunca
    // blanco: el blanco sobre el acento o el rojo se queda en 3:1.
    for (final Color color in <Color>[
      Tema.acento,
      Tema.acentoClaro,
      Tema.acentoGris,
      Tema.peligro,
      Tema.oro,
      Tema.exito,
    ]) {
      expect(contraste(Tema.tinta, color), greaterThanOrEqualTo(4.5));
    }
    expect(Tema.esquema.onPrimary, Tema.tinta);
  });

  // --- Inicio nuevo y Explorar ----------------------------------------------

  /// Una cancion de [artista] (o sin artista, si va vacio) que dura [segundos].
  Elemento cancionDe(String artista, int n, {double segundos = 200}) => Elemento(
        nombre: artista.isEmpty ? 'Suelta $n [s$n].mp3' : '$artista - Tema $n [${artista.toLowerCase()}$n].mp3',
        uri: 'content://audio/${artista.isEmpty ? 'suelta' : artista.toLowerCase()}$n',
        duracion: segundos,
        tamano: 1,
        audio: true,
      );

  /// Doce canciones: cinco de Ana, cuatro de Beto, dos de Coco y una suelta.
  final List<Elemento> doce = <Elemento>[
    for (int i = 1; i <= 5; i++) cancionDe('Ana', i),
    for (int i = 1; i <= 4; i++) cancionDe('Beto', i),
    for (int i = 1; i <= 2; i++) cancionDe('Coco', i),
    cancionDe('', 1),
  ];

  /// Lo que el canal responderia con esas canciones.
  String comoBiblioteca(List<Elemento> pistas) => jsonEncode(<String, Object>{
        'ok': true,
        'elementos': <Map<String, Object>>[
          for (final Elemento p in pistas)
            <String, Object>{'nombre': p.nombre, 'uri': p.uri, 'duracion': p.duracion, 'tamano': 1, 'audio': true},
        ],
      });

  group('inicio nuevo', () {
    final DateTime hoy = DateTime(2026, 10, 13, 12);
    int hace(int dias) => hoy.subtract(Duration(days: dias)).millisecondsSinceEpoch;
    String uri(String artista, int n) => cancionDe(artista, n).uri;

    setUp(() {
      RadiosFavoritas.instancia.reiniciar();
      Navegacion.busquedaPedida.value = null;
    });

    test('con menos de ocho canciones no hay nada hecho para ti', () {
      expect(HechoParaTi.armar(_biblioteca3, escuchas: const <String, Escucha>{}, ahora: hoy), isEmpty);
    });

    test('los mix diarios reparten a los artistas y no cambian en el mismo dia', () {
      final Map<String, Escucha> escuchas = <String, Escucha>{
        uri('Ana', 1): (veces: 10, ultima: hace(1)),
        uri('Beto', 1): (veces: 5, ultima: hace(1)),
        uri('Coco', 1): (veces: 1, ultima: hace(1)),
      };
      List<Mix> armar() => HechoParaTi.armar(
            doce,
            escuchas: escuchas,
            ahora: hoy,
            azar: Random(HechoParaTi.semillaDelDia(hoy)),
          );
      final List<Mix> mixes = armar();
      final List<Mix> diarios = mixes.where((Mix m) => m.clase == ClaseMix.diario).toList();

      expect(diarios.map((Mix m) => m.titulo), <String>['Mix diario 1', 'Mix diario 2', 'Mix diario 3']);
      // Cada uno empieza por lo mas oido de su artista: el sorteo es por escuchas.
      expect(diarios.map((Mix m) => m.pistas.first.uri), <String>[uri('Ana', 1), uri('Beto', 1), uri('Coco', 1)]);
      expect(diarios.first.subtitulo, 'Ana y mas');
      for (final Mix m in diarios) {
        expect(m.pistas.map((Elemento e) => e.uri).toSet(), hasLength(m.pistas.length), reason: 'sin repetir');
      }
      // La misma semilla, el mismo dia: los mismos mixes en el mismo orden.
      expect(
        armar().map((Mix m) => m.pistas.map((Elemento e) => e.uri).toList()).toList(),
        mixes.map((Mix m) => m.pistas.map((Elemento e) => e.uri).toList()).toList(),
      );
      expect(HechoParaTi.semillaDelDia(hoy), isNot(HechoParaTi.semillaDelDia(hoy.add(const Duration(days: 1)))));
    });

    test('redescubre trae lo que gustaba y lleva mas de un mes sin sonar', () {
      final Map<String, Escucha> escuchas = <String, Escucha>{
        uri('Ana', 1): (veces: 5, ultima: hace(40)),
        uri('Ana', 2): (veces: 5, ultima: hace(5)),
        uri('Beto', 1): (veces: 1, ultima: hace(60)),
        uri('Beto', 2): (veces: 1, ultima: hace(60)),
        uri('Coco', 1): (veces: 10, ultima: 0),
      };
      final List<Elemento> olvidadas = HechoParaTi.redescubre(
        doce,
        escuchas: escuchas,
        favoritas: <String>{uri('Beto', 1)},
        ahora: hoy,
      );
      // La favorita delante; la reciente, la poco oida y la sin fecha, fuera.
      expect(olvidadas.map((Elemento e) => e.uri), <String>[uri('Beto', 1), uri('Ana', 1)]);
    });

    test('sin escuchar y tu repeticion salen de las escuchas', () {
      final Map<String, Escucha> escuchas = <String, Escucha>{
        uri('Ana', 1): (veces: 9, ultima: hace(40)),
        uri('Ana', 2): (veces: 5, ultima: hace(5)),
        uri('Beto', 3): (veces: 9, ultima: hace(1)),
        uri('Beto', 4): (veces: 1, ultima: hace(1)),
      };
      expect(HechoParaTi.sinEscuchar(doce, escuchas), hasLength(doce.length - 4));
      expect(
        HechoParaTi.tuRepeticion(doce, escuchas: escuchas, ahora: hoy).map((Elemento e) => e.uri),
        <String>[uri('Beto', 3), uri('Ana', 2)],
        reason: 'lo de hace mas de un mes y lo oido una vez no es repeticion',
      );
    });

    test('hay mix de cada artista con tres canciones o mas, del mas oido al menos', () {
      final List<Mix> mixes = HechoParaTi.mixesDeArtista(
        doce,
        escuchas: <String, Escucha>{uri('Beto', 2): (veces: 9, ultima: hace(1))},
        azar: Random(7),
      );
      expect(mixes.map((Mix m) => m.titulo), <String>['Mix de Beto', 'Mix de Ana']);
      final Mix beto = mixes.first;
      expect(beto.pistas.first.uri, uri('Beto', 2), reason: 'lo suyo, de lo mas oido a lo menos');
      expect(beto.pistas.where((Elemento e) => e.artista == 'Beto'), hasLength(4));
      expect(beto.pistas, hasLength(6), reason: 'y una de otro por cada dos suyas');
    });

    test('los mixes de animo salen de la energia y los pequenios no se ensenian', () {
      final List<Elemento> pistas = <Elemento>[
        for (int i = 0; i < 12; i++) cancionDe('Dj', i),
        cancionDe('Dj', 99, segundos: 1800),
      ];
      final Map<String, double> percentiles = <String, double>{
        for (int i = 0; i < 12; i++) pistas[i].uri: i / 11,
        pistas.last.uri: 1,
      };
      final List<Mix> mixes = HechoParaTi.mixesPorAnimo(
        pistas,
        percentil: (String u) => percentiles[u],
        // Una tranquila pero con pulso rapido: tambien es para moverse.
        rasgos: (String u) => u == pistas[2].uri ? const Rasgos(bpm: 124, confianza: 0.8, energia: 0.2) : null,
        azar: Random(1),
      );
      expect(mixes.map((Mix m) => m.titulo), <String>['Para moverse', 'Sesion DJ'],
          reason: 'Tranqui y Para concentrarte se quedan en menos de cinco');
      expect(mixes.first.pistas.map((Elemento e) => e.uri),
          unorderedEquals(<String>[for (final int i in <int>[2, 8, 9, 10, 11]) pistas[i].uri]));
      final Mix sesion = mixes.last;
      expect(sesion.comoDj, isTrue);
      expect(sesion.modoDj, ModoDj.arco);
      expect(sesion.pistas, hasLength(12), reason: 'lo de media hora no entra en una mezcla');
    });

    test('la llegada se dice en dias y lo de hace mucho no se dice', () {
      final int ahora = hoy.millisecondsSinceEpoch ~/ 1000;
      expect(cuandoLlego(0, hoy), isNull);
      expect(cuandoLlego(ahora, hoy), 'hoy');
      expect(cuandoLlego(ahora - 86400, hoy), 'ayer');
      expect(cuandoLlego(ahora - 3 * 86400, hoy), 'hace 3 dias');
      expect(cuandoLlego(ahora - 30 * 86400, hoy), isNull);
    });

    test('los ejemplos de Pidele cambian con la hora', () {
      expect(PastillaPidele.ejemplos(3), isNot(PastillaPidele.ejemplos(14)));
      expect(PastillaPidele.ejemplos(14), contains('salsa para cocinar'));
    });

    test('los audios a medias se leen de lo ultimo a lo primero', () async {
      await Posiciones.audio.guardar('a', const Duration(minutes: 5), const Duration(minutes: 40));
      await Posiciones.audio.guardar('b', const Duration(minutes: 9), const Duration(minutes: 60));
      final Map<String, Duration> todas = await Posiciones.audio.todas();
      expect(todas.keys, <String>['b', 'a']);
      expect(todas['a'], const Duration(minutes: 5));
    });

    testWidgets('con una biblioteca pequenia las secciones nuevas no salen', (WidgetTester tester) async {
      biblioteca = _conCanciones;
      await abrirInicio(tester);
      // El catalogo es una base de datos de verdad: necesita tiempo real.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      expect(find.text('Pidele a Tumbao'), findsOneWidget);
      expect(find.text('Recien descargado'), findsOneWidget);
      expect(find.text('Anadido recientemente'), findsNothing);
      expect(find.byTooltip('Explorar'), findsOneWidget);
      expect(find.byTooltip('Ajustes'), findsOneWidget);
      for (final String seccion in <String>[
        'Hecho para ti',
        'Tus mixes',
        'Radio favorita',
        'Sin perdida',
        'Episodios a medias',
        'Tus me gusta',
      ]) {
        expect(find.text(seccion), findsNothing, reason: seccion);
      }
    });

    testWidgets('con biblioteca grande salen hecho para ti y tus mixes, y el mix se mezcla como DJ',
        (WidgetTester tester) async {
      biblioteca = comoBiblioteca(doce);
      Ritmos.instancia.ponerParaPruebas(<String, Rasgos>{
        for (int i = 0; i < doce.length; i++)
          doce[i].uri: Rasgos(bpm: 100.0 + 3 * i, confianza: 0.8, energia: i / 11),
      });
      await abrirInicio(tester);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();

      final Finder lista = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(find.text('Hecho para ti'), 200, scrollable: lista);
      expect(find.text('Mix diario 1'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Tus mixes'), 200, scrollable: lista);
      await tester.scrollUntilVisible(find.text('Mix de Ana'), 200, scrollable: lista);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Mix de Ana'));
      await tester.pumpAndSettle();
      expect(find.byType(PantallaMix), findsOneWidget);
      expect(find.text('Reproducir'), findsOneWidget);
      final Mix mix = tester.widget<PantallaMix>(find.byType(PantallaMix)).mix;
      expect(mix.pistas.where((Elemento e) => e.artista == 'Ana'), hasLength(5));

      await tester.tap(find.text('Mezcla DJ'));
      await tester.pumpAndSettle();
      expect(EstadoReproductor.instancia.cola.map((Elemento e) => e.uri),
          unorderedEquals(mix.pistas.map((Elemento e) => e.uri)));
    });

    testWidgets('la Sesion DJ mezcla con su boton grande', (WidgetTester tester) async {
      comoElTelefono(tester);
      final Mix sesion = Mix(
        titulo: 'Sesion DJ',
        subtitulo: 'Todo lo analizado',
        pistas: doce.take(8).toList(),
        clase: ClaseMix.sesionDj,
        modoDj: ModoDj.arco,
      );
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: PantallaMix(mix: sesion)));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(FilledButton, 'Mezcla DJ'), findsOneWidget);
      expect(find.text('Reproducir'), findsOneWidget, reason: 'en orden sigue a mano');
      await tester.tap(find.widgetWithText(FilledButton, 'Mezcla DJ'));
      await tester.pumpAndSettle();
      expect(EstadoReproductor.instancia.cola, hasLength(8));
    });

    testWidgets('el artista tiene su boton Mix', (WidgetTester tester) async {
      comoElTelefono(tester);
      await tester.pumpWidget(MaterialApp(
        theme: Tema.construir(),
        home: PantallaArtista(artista: 'Ana', pistas: doce.take(5).toList()),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Mix'));
      await tester.pumpAndSettle();
      expect(find.text('Mix de Ana'), findsOneWidget);
      await tester.tap(find.text('Reproducir'));
      await tester.pumpAndSettle();
      expect(EstadoReproductor.instancia.cola, hasLength(5));
    });

    testWidgets('un ejemplo de Pidele se abre ya escrito', (WidgetTester tester) async {
      comoElTelefono(tester);
      await tester.pumpWidget(MaterialApp(
        theme: Tema.construir(),
        home: const Scaffold(body: PastillaPidele(hora: 14)),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing, reason: 'parece un campo, pero no lo es');

      await tester.tap(find.text('salsa para cocinar'));
      // Sin pumpAndSettle: lo que haga Pidele por dentro no es cosa de esta prueba.
      for (int i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.widget<PantallaPidele>(find.byType(PantallaPidele)).frase, 'salsa para cocinar');
    });
  });

  group('explorar', () {
    final List<Uri> pedidas = <Uri>[];

    setUp(() {
      pedidas.clear();
      RadioMundial.transporte = (Uri u) async {
        pedidas.add(u);
        return '[]';
      };
      RadiosFavoritas.instancia.reiniciar();
      Navegacion.busquedaPedida.value = null;
    });

    testWidgets('se abre desde Inicio sin tocar la red', (WidgetTester tester) async {
      biblioteca = _conCanciones;
      await abrirInicio(tester);
      await tester.tap(find.byTooltip('Explorar'));
      await tester.pumpAndSettle();

      expect(find.byType(PantallaExplorar), findsOneWidget);
      for (final String ficha in <String>[
        'Radio en vivo',
        'Podcasts',
        'Sin perdida',
        'Sesiones de DJ',
        'Conciertos',
        'YouTube Music',
        'Salsa',
      ]) {
        expect(find.text(ficha), findsOneWidget, reason: ficha);
      }
      expect(find.text('Pidele a Tumbao'), findsOneWidget);
      expect(pedidas, isEmpty, reason: 'la radio solo se pide al tocarla');
      expect(llamadas.where((MethodCall c) => c.method == 'buscar'), isEmpty);
    });

    testWidgets('una ficha con fuente lleva a Descargar y busca alli', (WidgetTester tester) async {
      await abrirInicio(tester);
      await tester.tap(find.byTooltip('Explorar'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Sesiones de DJ'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sesiones de DJ'));
      await tester.pumpAndSettle();

      expect(find.byType(PantallaExplorar), findsNothing);
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'dj set');
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'hearthis')).selected, isTrue);
      final MethodCall busqueda = llamadas.lastWhere((MethodCall c) => c.method == 'buscar');
      expect((busqueda.arguments as Map<dynamic, dynamic>)['fuente'], 'hearthis');
      expect(Navegacion.busquedaPedida.value, isNull, reason: 'atendida una sola vez');
    });

    testWidgets('desde Descargar vacio se explora y se vuelve con la fuente puesta',
        (WidgetTester tester) async {
      await abrir(tester);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Musica'), findsNothing);

      await tester.ensureVisible(find.text('Explorar todo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Explorar todo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Podcasts'));
      await tester.pumpAndSettle();

      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Podcasts')).selected, isTrue);
      expect(llamadas.where((MethodCall c) => c.method == 'buscar'), isEmpty,
          reason: 'sin texto solo se elige la fuente');
    });

    testWidgets('sin perdida ofrece sus vias y la radio se abre en FLAC', (WidgetTester tester) async {
      await abrirInicio(tester);
      await tester.tap(find.byTooltip('Explorar'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sin perdida'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Radios en FLAC'));
      await tester.pumpAndSettle();

      expect(find.byType(PantallaRadio), findsOneWidget);
      expect(pedidas.single.queryParameters['codec'], 'FLAC');
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Sin perdida')).selected, isTrue);
    });

    testWidgets('la radio se abre con el atajo que se le pida', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: PantallaRadio(inicial: PantallaRadio.filtroDe('Salsa')),
      ));
      await tester.pumpAndSettle();
      expect(pedidas.single.queryParameters['tag'], 'salsa');
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Salsa')).selected, isTrue);

      // Sin atajo, como siempre: las mas votadas.
      pedidas.clear();
      await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: PantallaRadio(key: UniqueKey())));
      await tester.pumpAndSettle();
      expect(pedidas.single.queryParameters.containsKey('tag'), isFalse);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Populares')).selected, isTrue);
    });
  });

  group('descubre', () {
    const String conArtistas = '{"ok":true,"elementos":['
        '{"nombre":"Marc Anthony - Vivir Mi Vida [v1].opus","tamano":100,"duracion":250,"audio":true,"uri":"content://audio/1"},'
        '{"nombre":"Marc Anthony - Valio La Pena [v2].opus","tamano":100,"duracion":250,"audio":true,"uri":"content://audio/2"},'
        '{"nombre":"Celia Cruz - La Negra Tiene Tumbao [v3].opus","tamano":100,"duracion":250,"audio":true,"uri":"content://audio/3"}]}';
    String pista(String video, String titulo, String autor, {int duracion = 240}) =>
        '{"titulo":"$titulo","autor":"$autor","duracion":$duracion,'
        '"url":"https://www.youtube.com/watch?v=$video","miniatura":""}';
    String lista(List<String> pistas) => '{"ok":true,"titulo":"Mix","resultados":[${pistas.join(',')}]}';

    /// Lo que deja guardado una semana ya armada.
    final String guardada = jsonEncode(<String, Object>{
      'hecha': DateTime.now().millisecondsSinceEpoch,
      'artistas': <String>['Marc Anthony', 'Celia Cruz'],
      'pistas': <Map<String, Object>>[
        for (final (String v, String t, String a) in <(String, String, String)>[
          ('n1', 'Aguanile', 'Marc Anthony - Topic'),
          ('n2', 'Quimbara', 'Celia Cruz - Topic'),
          ('n3', 'Idilio', 'Willie Colon - Topic'),
        ])
          <String, Object>{
            'titulo': t,
            'autor': a,
            'duracion': 240,
            'url': 'https://www.youtube.com/watch?v=$v',
            'miniatura': '',
          },
      ],
    });

    test('se arma con la radio de tus artistas, sin lo que ya tienes', () async {
      biblioteca = conArtistas;
      for (final String v in <String>['1', '2', '3']) {
        await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=v$v', audio: true, uri: 'content://audio/$v');
      }
      final String deMarc = lista(<String>[
        pista('v1', 'Vivir Mi Vida', 'Marc Anthony - Topic'),
        pista('x9', 'Marc Anthony - Valió La Pena (Official Video)', 'MarcAnthonyVEVO'),
        pista('n1', 'Aguanile', 'Marc Anthony - Topic'),
        pista('n3', 'Idilio', 'Willie Colón - Topic'),
      ]);
      listas = <String, String>{
        Descubre.radioDe('v1'): deMarc,
        Descubre.radioDe('v2'): deMarc,
        Descubre.radioDe('v3'): lista(<String>[
          pista('v3', 'La Negra Tiene Tumbao', 'Celia Cruz - Topic'),
          pista('n2', 'Quimbara', 'Celia Cruz - Topic'),
          pista('n4', 'Willie Colón - Idilio (Video Oficial)', 'WillieColonVEVO'),
          pista('n5', 'Salsa mix 1 hora', 'Salsa Siempre', duracion: 3600),
        ]),
      };

      await Descubre.instancia.rehacer();

      final Descubre d = Descubre.instancia;
      expect(d.pistas.map((Resultado r) => r.titulo), <String>['Aguanile', 'Quimbara', 'Idilio']);
      expect(d.artistas, <String>['Marc Anthony', 'Celia Cruz']);
      expect(llamadas.where((MethodCall c) => c.method == 'buscar'), isEmpty,
          reason: 'las semillas se bajaron de YouTube: su radio sale sin buscar');

      // Queda guardada: la proxima vez no hace falta la red.
      d.reiniciar();
      await d.cargar();
      expect(d.pistas, hasLength(3));
      llamadas.clear();
      await d.rehacerSiToca();
      expect(llamadas.where((MethodCall c) => c.method == 'importarLista'), isEmpty, reason: 'aun no paso la semana');
    });

    test('sin red se queda la lista de antes', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{Descubre.clave: guardada});
      biblioteca = conArtistas;
      await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=v1', audio: true, uri: 'content://audio/1');
      listas = <String, String>{
        for (final String v in <String>['v1', 'v2', 'v3']) Descubre.radioDe(v): '{"ok":false,"error":"sin red"}',
      };
      respuestas = <String, String>{'ytmusic': '{"ok":false,"error":"sin red"}'};
      await Descubre.instancia.cargar();
      await Descubre.instancia.rehacer();
      expect(Descubre.instancia.pistas, hasLength(3));
      expect(Descubre.instancia.armando, isFalse);
    });

    /// La biblioteca de conArtistas con sus videos, y la radio de cada uno.
    Future<void> conRadios() async {
      biblioteca = conArtistas;
      for (final String v in <String>['1', '2', '3']) {
        await Catalogo.instancia.registrar('https://www.youtube.com/watch?v=v$v', audio: true, uri: 'content://audio/$v');
      }
      final String deMarc = lista(<String>[
        pista('v1', 'Vivir Mi Vida', 'Marc Anthony - Topic'),
        pista('n1', 'Aguanile', 'Marc Anthony - Topic'),
        pista('n3', 'Idilio', 'Willie Colón - Topic'),
      ]);
      listas = <String, String>{
        Descubre.radioDe('v1'): deMarc,
        Descubre.radioDe('v2'): deMarc,
        Descubre.radioDe('v3'): lista(<String>[
          pista('v3', 'La Negra Tiene Tumbao', 'Celia Cruz - Topic'),
          pista('n2', 'Quimbara', 'Celia Cruz - Topic'),
        ]),
      };
    }

    String mezclas(List<MezclaInteligente> m) =>
        jsonEncode(<Map<String, Object>>[for (final MezclaInteligente x in m) x.aJson()]);

    List<String> descargadas() => <String>[
          for (final MethodCall c in llamadas.where((MethodCall c) => c.method == 'descargar'))
            '${(c.arguments as Map<dynamic, dynamic>)['url']}',
        ];

    test('una mezcla baja de las radios de tus artistas y deja sus canciones en su lista', () async {
      await conRadios();
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveMezclas: mezclas(<MezclaInteligente>[
          const MezclaInteligente(id: 'para-ti', nombre: 'Lo mio', tipo: TipoMezcla.paraTi, cuantas: 2),
        ]),
      });
      final DescargasInteligentes d = DescargasInteligentes.instancia;

      expect(await d.revisar(), 2);

      expect(descargadas(), hasLength(2));
      expect(descargadas().toSet(), hasLength(2), reason: 'sin repetir');
      expect(d.deMezcla('para-ti'), hasLength(2));
      expect(Listas.instancia.contiene('Lo mio', 'content://audio/99'), isTrue);
      expect(d.mezcla('para-ti')!.renovada, greaterThan(0));
      expect(d.mezcla('para-ti')!.vueltas, 1);

      // Aun no le toca y ya tiene las suyas: no se baja nada mas.
      llamadas.clear();
      expect(await d.revisar(), 0);
      expect(descargadas(), isEmpty);
    });

    test('al renovarse se borra lo que bajo y no tocaste; lo escuchado se queda', () async {
      await conRadios();
      final int hace8Dias = DateTime.now().subtract(const Duration(days: 8)).millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveMezclas: mezclas(<MezclaInteligente>[
          MezclaInteligente(id: 'para-ti', nombre: 'Lo mio', tipo: TipoMezcla.paraTi, cuantas: 1, renovada: hace8Dias),
        ]),
        DescargasInteligentes.claveBajadas: jsonEncode(<Map<String, Object>>[
          BajadaInteligente(url: 'https://www.youtube.com/watch?v=v7', uri: 'content://audio/7', mezcla: 'para-ti', tanda: hace8Dias)
              .aJson(),
          BajadaInteligente(url: 'https://www.youtube.com/watch?v=v8', uri: 'content://audio/8', mezcla: 'para-ti', tanda: hace8Dias)
              .aJson(),
        ]),
      });
      await Catalogo.instancia.anotarEscucha('content://audio/8');
      final DescargasInteligentes d = DescargasInteligentes.instancia;

      await d.revisar();

      expect(
        <String>[
          for (final MethodCall c in llamadas.where((MethodCall c) => c.method == 'eliminar'))
            '${(c.arguments as Map<dynamic, dynamic>)['uri']}',
        ],
        <String>['content://audio/7'],
        reason: 'la escuchada no se borra nunca',
      );
      final MezclaInteligente m = d.mezcla('para-ti')!;
      expect(m.renovada, greaterThan(hace8Dias));
      expect(d.bajadas.map((BajadaInteligente b) => (b.uri, b.tanda)), <(String, int)>[('content://audio/99', m.renovada)],
          reason: 'la escuchada ya es tuya y entra una nueva de esta tanda');
    });

    test('renombrar cambia su lista y guardar como lista las hace tuyas', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveMezclas: mezclas(<MezclaInteligente>[
          const MezclaInteligente(id: 'para-ti', nombre: 'Descargas inteligentes', tipo: TipoMezcla.paraTi, activa: false),
        ]),
        DescargasInteligentes.claveBajadas: jsonEncode(<Map<String, Object>>[
          for (final String n in <String>['5', '6'])
            BajadaInteligente(url: 'https://www.youtube.com/watch?v=v$n', uri: 'content://audio/$n', mezcla: 'para-ti', tanda: 1)
                .aJson(),
        ]),
      });
      await Listas.instancia.anadirVarias('Descargas inteligentes', <String>['content://audio/5', 'content://audio/6']);
      final DescargasInteligentes d = DescargasInteligentes.instancia;
      await d.cargar();

      await d.cambiar(d.mezcla('para-ti')!.copiar(nombre: 'Mis joyas'));
      expect(Listas.instancia.nombres, contains('Mis joyas'));
      expect(Listas.instancia.nombres, isNot(contains('Descargas inteligentes')));
      expect(Listas.instancia.todas['Mis joyas'], <String>['content://audio/5', 'content://audio/6']);

      expect(await d.guardarComoLista('para-ti', 'Para siempre'), 2);
      expect(Listas.instancia.todas['Para siempre'], <String>['content://audio/5', 'content://audio/6']);
      expect(d.deMezcla('para-ti'), isEmpty, reason: 'ya son tuyas: no se borraran al renovarse');
      expect(await d.guardarComoLista('para-ti', 'Para siempre'), -1, reason: 'el nombre ya existe');
    });

    test('lo de la primera version pasa a ser la mezcla «Para ti», sin borrar nada', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveActivas: true,
        DescargasInteligentes.claveCuantas: 30,
        DescargasInteligentes.claveBajadas: jsonEncode(<Map<String, Object>>[
          <String, Object>{'url': 'https://www.youtube.com/watch?v=v9', 'uri': 'content://audio/9', 'semana': 2900},
        ]),
      });
      final DescargasInteligentes d = DescargasInteligentes.instancia;
      await d.cargar();
      final MezclaInteligente m = d.mezclas.single;
      expect((m.id, m.nombre, m.activa, m.cuantas, m.dias), ('para-ti', 'Descargas inteligentes', true, 30, 7));
      expect(d.bajadas.single.tanda, m.renovada, reason: 'es de esta tanda: no se borra al momento');
      expect(m.tocaRenovar(DateTime.now()), isFalse);
    });

    test('apagadas o sin wifi no bajan nada', () async {
      await conRadios();
      final DescargasInteligentes d = DescargasInteligentes.instancia;
      await d.revisarSiToca();
      expect(d.mezclas.single.activa, isFalse, reason: 'de fabrica, apagada');
      expect(descargadas(), isEmpty);

      redSinLimite = false;
      d.reiniciar();
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveMezclas: mezclas(<MezclaInteligente>[
          const MezclaInteligente(id: 'para-ti', nombre: 'Lo mio', tipo: TipoMezcla.paraTi),
        ]),
      });
      expect(await d.revisar(), 0);
      expect(d.aviso, contains('wifi'));
      expect(descargadas(), isEmpty);
    });

    test('con «solo cargando», sin enchufar no se baja nada', () async {
      await conRadios();
      cargando = false;
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveMezclas: mezclas(<MezclaInteligente>[
          const MezclaInteligente(id: 'para-ti', nombre: 'Lo mio', tipo: TipoMezcla.paraTi, cuantas: 2),
        ]),
        DescargasInteligentes.claveAjustes: jsonEncode(<String, Object>{'soloCargando': true}),
      });
      final DescargasInteligentes d = DescargasInteligentes.instancia;
      expect(await d.revisar(), 0);
      expect(d.aviso, contains('cargando'));
      cargando = true;
      expect(await d.revisar(), 2);
    });

    test('con el limite de espacio lleno no se baja mas', () async {
      await conRadios();
      biblioteca = '{"ok":true,"elementos":[{"nombre":"Marc Anthony - Vivir Mi Vida [v1].opus","tamano":3000000,'
          '"duracion":250,"audio":true,"uri":"content://audio/1"}]}';
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveMezclas: mezclas(<MezclaInteligente>[
          const MezclaInteligente(id: 'para-ti', nombre: 'Lo mio', tipo: TipoMezcla.paraTi, cuantas: 2),
        ]),
        DescargasInteligentes.claveBajadas: jsonEncode(<Map<String, Object>>[
          const BajadaInteligente(url: 'https://www.youtube.com/watch?v=v1', uri: 'content://audio/1', mezcla: 'otra', tanda: 1)
              .aJson(),
        ]),
        DescargasInteligentes.claveAjustes: jsonEncode(<String, Object>{'limiteMb': 2}),
      });
      final DescargasInteligentes d = DescargasInteligentes.instancia;
      expect(await d.revisar(), 0);
      expect(descargadas(), isEmpty);
      expect(d.aviso, contains('limite'));
    });

    test('con «buscar mejor calidad» se pregunta por cada nueva en las fuentes libres', () async {
      await conRadios();
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveMezclas: mezclas(<MezclaInteligente>[
          const MezclaInteligente(id: 'para-ti', nombre: 'Lo mio', tipo: TipoMezcla.paraTi, cuantas: 1),
        ]),
        DescargasInteligentes.claveAjustes: jsonEncode(<String, Object>{'mejorCalidad': true}),
      });
      // Lo recien bajado ya esta en la biblioteca, como en el telefono.
      biblioteca = conArtistas.replaceFirst(']}', ',{"nombre":"Marc Anthony - Aguanile [n1].opus","tamano":100,'
          '"duracion":240,"audio":true,"uri":"content://audio/99"}]}');
      expect(await DescargasInteligentes.instancia.revisar(), 1);
      final Set<String> fuentes = <String>{
        for (final MethodCall c in llamadas.where((MethodCall c) => c.method == 'buscar'))
          '${(c.arguments as Map<dynamic, dynamic>)['fuente']}',
      };
      expect(fuentes, containsAll(<String>['bandcamp', 'audius', 'jamendo']));
      expect(DescargasInteligentes.instancia.bajadas, hasLength(1), reason: 'sin nada mejor, se queda la de YouTube');
    });

    test('saltar una cancion de una mezcla apunta a su artista', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        DescargasInteligentes.claveBajadas: jsonEncode(<Map<String, Object>>[
          const BajadaInteligente(
            url: 'https://www.youtube.com/watch?v=n1', uri: 'content://audio/n1', mezcla: 'para-ti', tanda: 1,
            artista: 'Marc Anthony',
          ).aJson(),
        ]),
      });
      final DescargasInteligentes d = DescargasInteligentes.instancia;
      await d.anotarSalto('content://audio/n1');
      await d.anotarSalto('content://audio/no-es-de-ninguna');
      expect(d.saltos, <String, int>{'marc anthony': 1});
      d.reiniciar();
      await d.cargar();
      expect(d.saltos, <String, int>{'marc anthony': 1}, reason: 'queda guardado');
    });

    test('el modo viaje baja unas horas a una lista suya que no se renueva', () async {
      await conRadios();
      final DescargasInteligentes d = DescargasInteligentes.instancia;
      await d.cargar();
      final ({String lista, int canciones}) r = await d.modoViaje(
        horas: 1,
        plantilla: d.nueva(TipoMezcla.paraTi),
        ahora: DateTime(2026, 10, 18),
      );
      expect(r.lista, 'Viaje del 18 de octubre');
      expect(r.canciones, 3, reason: 'las tres de las radios que no tienes');
      expect(Listas.instancia.contiene('Viaje del 18 de octubre', 'content://audio/99'), isTrue);
      expect(d.bajadas, isEmpty, reason: 'son tuyas: no se borran al renovar');
    });

    testWidgets('los ajustes de la pantalla se guardan', (WidgetTester tester) async {
      redSinLimite = false;
      comoElTelefono(tester);
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: const PantallaInteligentes()));
      await tester.pumpAndSettle();
      expect(find.text('Modo viaje'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Solo cargando'), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Solo cargando'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.widgetWithText(ChoiceChip, '2 GB'), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.widgetWithText(ChoiceChip, '2 GB'));
      await tester.pumpAndSettle();
      final DescargasInteligentes d = DescargasInteligentes.instancia;
      expect((d.soloCargando, d.limiteMb, d.mejorCalidad), (true, 2048, false));
    });

    testWidgets('en su pantalla se cambia cantidad, cada cuanto y se anade por genero', (WidgetTester tester) async {
      redSinLimite = false;
      comoElTelefono(tester);
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: const PantallaInteligentes()));
      await tester.pumpAndSettle();
      expect(find.text('Descargas inteligentes'), findsWidgets);

      await tester.tap(find.text('Nueva mezcla'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ActionChip, 'Salsa'));
      await tester.pumpAndSettle();
      // Se abre su hoja para ajustarla.
      await tester.tap(find.widgetWithText(ChoiceChip, '50'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Cada 3 dias'));
      await tester.pumpAndSettle();

      final MezclaInteligente salsa = DescargasInteligentes.instancia.mezcla('genero:salsa')!;
      expect((salsa.nombre, salsa.cuantas, salsa.dias, salsa.activa), ('Mezcla de salsa', 50, 3, true));
      final SharedPreferences prefs = await tester.runAsync(SharedPreferences.getInstance) as SharedPreferences;
      expect(prefs.getString(DescargasInteligentes.claveMezclas), contains('"cuantas":50'));
    });

    testWidgets('Inicio la ensenia de lo guardado sin salir a la red', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{Descubre.clave: guardada});
      biblioteca = conArtistas;
      await abrirInicio(tester);

      final Finder titulo = find.widgetWithText(TituloEstante, 'Descubre');
      await tester.scrollUntilVisible(titulo, 300, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(find.text('Aguanile'), findsOneWidget);
      expect(find.text('Marc Anthony'), findsWidgets);
      expect(llamadas.where((MethodCall c) => c.method == 'importarLista' || c.method == 'buscar'), isEmpty);

      await tester.tap(find.descendant(of: titulo, matching: find.text('Ver todo')));
      await tester.pumpAndSettle();
      expect(find.byType(PantallaDescubre), findsOneWidget);
      expect(find.text('Canciones que no tienes, parecidas a lo que oyes de Marc Anthony y Celia Cruz.'), findsOneWidget);
    });

    testWidgets('bajar va en cola y marca las que ya tienes', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{Descubre.clave: guardada});
      comoElTelefono(tester);
      await tester.pumpWidget(MaterialApp(theme: Tema.construir(), home: const PantallaDescubre()));
      await tester.pumpAndSettle();

      Finder bajar(String titulo) =>
          find.descendant(of: find.widgetWithText(ListTile, titulo), matching: find.byTooltip('Bajar'));
      await tester.tap(bajar('Aguanile'));
      await tester.pump();
      await tester.tap(bajar('Quimbara'));
      await tester.pump();
      expect(find.byIcon(Icons.schedule_rounded), findsOneWidget, reason: 'espera a que acabe la primera');

      // El catalogo responde de verdad (SQLite): hay que dejarle tiempo real.
      for (int i = 0; i < 40 && find.byIcon(Icons.check_circle_rounded).evaluate().length < 2; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }

      final List<String> bajadas = <String>[
        for (final MethodCall c in llamadas.where((MethodCall c) => c.method == 'descargar'))
          '${(c.arguments as Map<dynamic, dynamic>)['url']}',
      ];
      expect(bajadas, <String>['https://www.youtube.com/watch?v=n1', 'https://www.youtube.com/watch?v=n2']);
      expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(2));
      expect(bajar('Idilio'), findsOneWidget);
    });
  });
}

/// Las mismas tres canciones de _conCanciones, ya como objetos.
final List<Elemento> _biblioteca3 = <Elemento>[
  for (final (String nombre, String uri) in <(String, String)>[
    ('Corazon Partio [c1].mp3', 'content://audio/1'),
    ('Bailando [c2].mp3', 'content://audio/2'),
    ('Amame [c3].mp3', 'content://audio/3'),
  ])
    Elemento(nombre: nombre, uri: uri, duracion: 100, tamano: 100, audio: true),
];

/// Tres canciones con tildes y duraciones distintas, para filtrar y ordenar.
const String _conCanciones = '{"ok":true,"elementos":['
    '{"nombre":"Corazon Partio [c1].mp3","tamano":100,"duracion":300,"audio":true,"uri":"content://audio/1"},'
    '{"nombre":"Bailando [c2].mp3","tamano":100,"duracion":100,"audio":true,"uri":"content://audio/2"},'
    '{"nombre":"Amame [c3].mp3","tamano":100,"duracion":200,"audio":true,"uri":"content://audio/3"}]}';

/// Lo que responde AniList, con un anime completo y otro minimo.
const String _aniListFalso = '{"data":{"Page":{"media":['
    '{"id":1,"title":{"romaji":"MEGALOBOX","english":"Megalo Box","native":"メガロボクス"},'
    '"synonyms":["Megalobox"],"coverImage":{"large":"","color":"#e4a15d"},"bannerImage":"",'
    '"description":"Joe pelea por <i>salir</i> de abajo.<br><br>(Source: Crunchyroll)",'
    '"genres":["Action","Drama"],"episodes":13,"averageScore":79,"seasonYear":2018,'
    '"format":"TV","status":"FINISHED","trailer":{"id":"abc123","site":"youtube"},'
    '"externalLinks":[{"site":"Crunchyroll","url":"https://www.crunchyroll.com/megalobox",'
    '"type":"STREAMING"},{"site":"Twitter","url":"https://x.com/m","type":"SOCIAL"}]},'
    '{"id":2,"title":{"romaji":"Frieren","english":null,"native":null},"coverImage":{}}'
    ']}}}';
