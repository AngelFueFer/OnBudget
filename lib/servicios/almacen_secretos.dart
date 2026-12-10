import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// Guarda secretos (claves privadas, tokens) fuera de SharedPreferences.
// En Android van cifrados con una clave del Keystore, que no sale del móvil ni entra en las copias de seguridad.
// Se puede sustituir en los tests por AlmacenSecretosMemoria.
abstract class AlmacenSecretos {
  Future<String?> leer(String clave);
  Future<void> guardar(String clave, String valor);
  Future<void> borrar(String clave);
}

class AlmacenSecretosSeguro implements AlmacenSecretos {
  final FlutterSecureStorage _almacen;

  AlmacenSecretosSeguro([FlutterSecureStorage? almacen]) : _almacen = almacen ?? const FlutterSecureStorage();

  // Si el Keystore no puede descifrar (p. ej. datos restaurados en otro móvil), se trata como vacío:
  // el usuario vuelve a pegar la clave en vez de que la app falle al arrancar.
  @override
  Future<String?> leer(String clave) async {
    try {
      return await _almacen.read(key: clave);
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> guardar(String clave, String valor) => _almacen.write(key: clave, value: valor);

  @override
  Future<void> borrar(String clave) => _almacen.delete(key: clave);
}

class AlmacenSecretosMemoria implements AlmacenSecretos {
  final Map<String, String> valores;

  AlmacenSecretosMemoria([Map<String, String>? iniciales]) : valores = {...?iniciales};

  @override
  Future<String?> leer(String clave) async => valores[clave];

  @override
  Future<void> guardar(String clave, String valor) async => valores[clave] = valor;

  @override
  Future<void> borrar(String clave) async => valores.remove(clave);
}
