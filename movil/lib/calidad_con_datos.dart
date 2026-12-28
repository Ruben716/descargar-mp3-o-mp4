import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Bajar con menos calidad cuando se baja con datos moviles.
///
/// Con wifi se baja siempre lo mejor. Con datos moviles, si esto esta
/// encendido, el audio se limita a [tope] kb/s de origen: en YouTube es el Opus
/// de unos 70 kb/s en vez del de 127, casi la mitad de lo que se gasta. La
/// calidad que se apunta de cada cancion es la que llego de verdad, asi que la
/// etiqueta no miente.
class CalidadConDatos extends ChangeNotifier {
  CalidadConDatos._();

  static final CalidadConDatos instancia = CalidadConDatos._();

  static const String clave = 'calidad_con_datos_ahorrar';

  /// El tope del origen, en kb/s.
  static const int tope = 96;

  bool _ahorrar = false;
  bool _cargada = false;

  bool get ahorrar => _ahorrar;

  /// Si hay que ahorrar con esta conexion. Lee lo guardado la primera vez, y
  /// solo pregunta por la red si el ahorro esta encendido.
  Future<bool> aplica(Future<bool> Function() redSinLimite) async {
    await cargar();
    return _ahorrar && !await redSinLimite();
  }

  Future<void> cargar() async {
    if (_cargada) return;
    _cargada = true;
    try {
      _ahorrar = (await SharedPreferences.getInstance()).getBool(clave) ?? false;
      notifyListeners();
    } catch (_) {
      // Sin leerlo, se baja como siempre.
    }
  }

  Future<void> ponerAhorrar(bool valor) async {
    _ahorrar = valor;
    _cargada = true;
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setBool(clave, valor);
    } catch (_) {
      // Se queda en memoria hasta cerrar la app.
    }
  }

  @visibleForTesting
  void reiniciar() {
    _ahorrar = false;
    _cargada = false;
  }
}
