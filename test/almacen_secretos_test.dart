import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:presupuesto_familiar/servicios/almacen_secretos.dart';
import 'package:presupuesto_familiar/servicios/open_banking/config_open_banking.dart';
import 'package:presupuesto_familiar/servicios/open_banking/proveedor_bancario.dart';

// Almacén que falla siempre, como un móvil sin Keystore utilizable
class _AlmacenRoto implements AlmacenSecretos {
  @override
  Future<String?> leer(String clave) async => null;
  @override
  Future<void> guardar(String clave, String valor) async => throw PlatformException(code: 'sin_keystore');
  @override
  Future<void> borrar(String clave) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Clave privada del banco fuera de SharedPreferences', () {
    late AlmacenSecretosMemoria secretos;

    setUp(() {
      secretos = AlmacenSecretosMemoria();
      ConfigOpenBanking.secretos = secretos;
    });

    test('al guardar, la clave va al almacén seguro y no a SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({});
      await ConfigOpenBanking.guardar(
        proveedor: TipoProveedor.enableBanking,
        idAplicacion: 'app-1',
        clavePrivada: ' PEM-SECRETO ',
        urlVuelta: 'https://mi.web/banco',
        pais: 'es',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DBKeys.clavePrivadaBancaria), isNull);
      expect(secretos.valores[DBKeys.clavePrivadaBancaria], 'PEM-SECRETO');
      expect(prefs.getString(DBKeys.idAplicacionBancaria), 'app-1');
    });

    test('una clave de una versión anterior se migra y se borra de SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({DBKeys.clavePrivadaBancaria: 'PEM-VIEJO'});
      await ConfigOpenBanking.cargar();
      final prefs = await SharedPreferences.getInstance();
      expect(ConfigOpenBanking.clavePrivada, 'PEM-VIEJO');
      expect(secretos.valores[DBKeys.clavePrivadaBancaria], 'PEM-VIEJO');
      expect(prefs.getString(DBKeys.clavePrivadaBancaria), isNull);
    });

    test('si ya hay clave en el almacén seguro manda esa y se limpia la copia vieja', () async {
      secretos.valores[DBKeys.clavePrivadaBancaria] = 'PEM-NUEVO';
      SharedPreferences.setMockInitialValues({DBKeys.clavePrivadaBancaria: 'PEM-VIEJO'});
      await ConfigOpenBanking.cargar();
      final prefs = await SharedPreferences.getInstance();
      expect(ConfigOpenBanking.clavePrivada, 'PEM-NUEVO');
      expect(prefs.getString(DBKeys.clavePrivadaBancaria), isNull);
    });

    test('si el almacén seguro falla no se pierde la clave antigua', () async {
      ConfigOpenBanking.secretos = _AlmacenRoto();
      SharedPreferences.setMockInitialValues({DBKeys.clavePrivadaBancaria: 'PEM-VIEJO'});
      await ConfigOpenBanking.cargar();
      final prefs = await SharedPreferences.getInstance();
      expect(ConfigOpenBanking.clavePrivada, 'PEM-VIEJO');
      expect(prefs.getString(DBKeys.clavePrivadaBancaria), 'PEM-VIEJO');
    });

    test('guardar una clave vacía la borra del almacén seguro', () async {
      secretos.valores[DBKeys.clavePrivadaBancaria] = 'PEM';
      SharedPreferences.setMockInitialValues({});
      await ConfigOpenBanking.guardar(
        proveedor: TipoProveedor.enableBanking,
        idAplicacion: '',
        clavePrivada: '  ',
        urlVuelta: '',
        pais: 'ES',
      );
      expect(secretos.valores.containsKey(DBKeys.clavePrivadaBancaria), isFalse);
      expect(ConfigOpenBanking.configurada, isFalse);
    });
  });

  test('AlmacenSecretosSeguro lee, guarda y borra con flutter_secure_storage', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final almacen = AlmacenSecretosSeguro();
    await almacen.guardar('k', 'v');
    expect(await almacen.leer('k'), 'v');
    await almacen.borrar('k');
    expect(await almacen.leer('k'), isNull);
  });
}
