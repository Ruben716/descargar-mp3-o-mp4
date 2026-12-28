import 'dart:convert';

import 'package:descargador_movil/calidad.dart';
import 'package:descargador_movil/calidad_con_datos.dart';
import 'package:descargador_movil/nucleo.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Bajar con menos calidad con datos moviles, e importar musica propia.
const MethodChannel _canal = MethodChannel('com.ruben.descargador/nucleo');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final List<MethodCall> llamadas = <MethodCall>[];
  bool conWifi = true;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    CalidadConDatos.instancia.reiniciar();
    llamadas.clear();
    conWifi = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_canal,
        (MethodCall llamada) async {
      llamadas.add(llamada);
      switch (llamada.method) {
        case 'redSinLimite':
          return conWifi;
        case 'descargar':
          return '{"ok":true,"archivos":["content://audio/1"],"origen":{"codec":"opus","kbps":70.0}}';
        default:
          return '{"ok":true}';
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_canal, null);
  });

  Map<dynamic, dynamic> pedidoDeDescarga() =>
      llamadas.singleWhere((MethodCall c) => c.method == 'descargar').arguments as Map<dynamic, dynamic>;

  group('el tope en los ajustes', () {
    test('solo va al nucleo en audio', () {
      const Ajustes audio = Ajustes(url: 'https://x', soloAudio: true, topeKbps: 96);
      expect(audio.aMapa()['topeKbps'], 96);
      expect(audio.copiar(url: 'https://y').topeKbps, 96, reason: 'copiar lo conserva');
      expect(audio.copiar(topeKbps: 0).aMapa()['topeKbps'], 0);
      const Ajustes video = Ajustes(url: 'https://x', topeKbps: 96);
      expect(video.aMapa()['topeKbps'], 0, reason: 'un video no tiene audio suelto que limitar');
      expect(const Ajustes(url: 'https://x', soloAudio: true).aMapa()['topeKbps'], 0);
    });
  });

  group('ahorrar datos al bajar', () {
    test('de fabrica esta apagado y se acuerda de lo que se elija', () async {
      expect(CalidadConDatos.instancia.ahorrar, isFalse);
      await CalidadConDatos.instancia.ponerAhorrar(true);
      expect((await SharedPreferences.getInstance()).getBool(CalidadConDatos.clave), isTrue);

      CalidadConDatos.instancia.reiniciar();
      await CalidadConDatos.instancia.cargar();
      expect(CalidadConDatos.instancia.ahorrar, isTrue);
    });

    test('apagado no pone tope ni siquiera mira la red', () async {
      await Nucleo.descargar(const Ajustes(url: 'https://x', soloAudio: true));
      expect(pedidoDeDescarga()['topeKbps'], 0);
      expect(llamadas.map((MethodCall c) => c.method), <String>['descargar']);
    });

    test('encendido, con wifi baja lo mejor', () async {
      await CalidadConDatos.instancia.ponerAhorrar(true);
      await Nucleo.descargar(const Ajustes(url: 'https://x', soloAudio: true));
      expect(pedidoDeDescarga()['topeKbps'], 0);
    });

    test('encendido, con datos moviles pone el tope', () async {
      await CalidadConDatos.instancia.ponerAhorrar(true);
      conWifi = false;
      await Nucleo.descargar(const Ajustes(url: 'https://x', soloAudio: true));
      expect(pedidoDeDescarga()['topeKbps'], CalidadConDatos.tope);
    });

    test('un video con datos no lleva tope: no es audio', () async {
      await CalidadConDatos.instancia.ponerAhorrar(true);
      conWifi = false;
      await Nucleo.descargar(const Ajustes(url: 'https://x'));
      expect(pedidoDeDescarga()['topeKbps'], 0);
      expect(llamadas.map((MethodCall c) => c.method), isNot(contains('redSinLimite')));
    });

    test('lo que llega se apunta tal cual: el origen que dice el nucleo, no el tope', () async {
      await CalidadConDatos.instancia.ponerAhorrar(true);
      conWifi = false;
      final ({List<String> archivos, CalidadAudio? origen}) r =
          await Nucleo.descargar(const Ajustes(url: 'https://x', soloAudio: true));
      expect(r.origen?.etiqueta, 'Opus 70 kb/s');
    });
  });

  group('importar musica propia', () {
    void responder(Object? Function() cuerpo) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_canal,
          (MethodCall llamada) async {
        llamadas.add(llamada);
        return llamada.method == 'importarMusica' ? jsonEncode(cuerpo()) : '{"ok":true}';
      });
    }

    test('cada cancion llega con su calidad real', () async {
      responder(() => <String, Object?>{
            'ok': true,
            'importados': <Map<String, Object?>>[
              <String, Object?>{
                'uri': 'content://audio/10',
                'nombre': 'Disco - Tema.flac',
                'calidad': <String, Object?>{'codec': 'flac', 'kbps': null, 'hz': 96000, 'bits': 24},
              },
              <String, Object?>{'uri': 'content://audio/11', 'nombre': 'Raro.wv', 'calidad': null},
            ],
            'repetidos': 1,
            'fallidos': 0,
          });
      final ImportacionMusica? r = await Nucleo.importarMusica();
      expect(r!.importados, hasLength(2));
      expect(r.importados.first.calidad?.etiqueta, 'FLAC · 24 bits · 96 kHz');
      expect(r.importados.first.calidad?.hiRes, isTrue);
      expect(r.importados.last.calidad, isNull, reason: 'lo que no se sabe medir queda sin etiqueta');
      expect(r.resumen, '2 canciones importadas · 1 ya estaba');
    });

    test('el resumen habla en singular y cuenta los fallos', () {
      const ImportacionMusica uno = ImportacionMusica(
        importados: <({String uri, String nombre, CalidadAudio? calidad})>[(uri: 'u', nombre: 'n', calidad: null)],
        repetidos: 0,
        fallidos: 2,
      );
      expect(uno.resumen, '1 cancion importada · 2 no se pudieron copiar');
      expect(
        const ImportacionMusica(
          importados: <({String uri, String nombre, CalidadAudio? calidad})>[],
          repetidos: 3,
          fallidos: 0,
        ).resumen,
        '3 ya estaban',
      );
      expect(
        const ImportacionMusica(
          importados: <({String uri, String nombre, CalidadAudio? calidad})>[],
          repetidos: 0,
          fallidos: 0,
        ).resumen,
        'No se importo nada.',
      );
    });

    test('si el usuario se echa atras no hay nada que hacer', () async {
      responder(() => <String, Object?>{'ok': false, 'cancelado': true});
      expect(await Nucleo.importarMusica(), isNull);
    });

    test('un fallo del telefono sale como ErrorNucleo con su mensaje', () async {
      responder(() => <String, Object?>{'ok': false, 'error': 'No hay donde elegir archivos en este telefono.'});
      await expectLater(
        Nucleo.importarMusica(),
        throwsA(isA<ErrorNucleo>().having((ErrorNucleo e) => e.mensaje, 'mensaje', contains('donde elegir'))),
      );
    });
  });
}
