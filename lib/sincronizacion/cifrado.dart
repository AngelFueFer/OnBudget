import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/constants/app_strings.dart';

// Errores del cifrado. El código se traduce en la interfaz; nunca se muestra tal cual.
enum ErrorCifrado {
  kdfInseguro, // El servidor propone parámetros de Argon2id más débiles que el mínimo de la app
  datosDanados, // Paquete con formato desconocido o que no supera la comprobación de integridad
}

class ExcepcionCifrado implements Exception {
  final ErrorCifrado error;
  const ExcepcionCifrado(this.error);

  @override
  String toString() => 'ExcepcionCifrado(${error.name})';
}

// Parámetros de Argon2id de un usuario. Viajan al servidor tal cual (el servidor no los entiende)
// y vuelven en /kdf para que otro dispositivo derive la misma clave.
class ParametrosKdf {
  static const String _algoritmo = 'algoritmo';
  static const String _memoria = 'memoriaKiB';
  static const String _iteraciones = 'iteraciones';
  static const String _paralelismo = 'paralelismo';
  static const String _sal = 'sal';

  final String algoritmo;
  final int memoriaKiB;
  final int iteraciones;
  final int paralelismo;
  final List<int> sal;

  const ParametrosKdf({
    required this.algoritmo,
    required this.memoriaKiB,
    required this.iteraciones,
    required this.paralelismo,
    required this.sal,
  });

  // Parámetros para una cuenta nueva, con sal aleatoria
  factory ParametrosKdf.nuevos() => ParametrosKdf(
    algoritmo: AppStrings.kdfArgon2id,
    memoriaKiB: AppNumbers.kdfMemoriaKiB,
    iteraciones: AppNumbers.kdfIteraciones,
    paralelismo: AppNumbers.kdfParalelismo,
    sal: CifradoSincronizacion.bytesAleatorios(AppNumbers.bytesSal),
  );

  Map<String, Object?> toJson() => {
    _algoritmo: algoritmo,
    _memoria: memoriaKiB,
    _iteraciones: iteraciones,
    _paralelismo: paralelismo,
    _sal: base64.encode(sal),
  };

  // Devuelve null si faltan datos o tienen otro tipo
  static ParametrosKdf? leer(Object? json) {
    if (json is! Map) return null;
    final algoritmo = json[_algoritmo];
    final memoria = json[_memoria];
    final iteraciones = json[_iteraciones];
    final paralelismo = json[_paralelismo] ?? AppNumbers.kdfParalelismo;
    final sal = json[_sal];
    if (algoritmo is! String || memoria is! int || iteraciones is! int || paralelismo is! int || sal is! String) {
      return null;
    }
    try {
      return ParametrosKdf(
        algoritmo: algoritmo,
        memoriaKiB: memoria,
        iteraciones: iteraciones,
        paralelismo: paralelismo,
        sal: base64.decode(sal),
      );
    } on FormatException {
      return null;
    }
  }

  // La app nunca deriva con parámetros más débiles que el mínimo, los dicte quien los dicte
  bool get seguros =>
      algoritmo == AppStrings.kdfArgon2id &&
      memoriaKiB >= AppNumbers.kdfMemoriaMinimaKiB &&
      iteraciones >= AppNumbers.kdfIteracionesMinimas &&
      paralelismo >= 1 &&
      sal.length >= AppNumbers.bytesSal;
}

// Lo que sale de la contraseña maestra: una clave para cifrar la clave privada (nunca sale del móvil)
// y una huella de acceso que se envía al servidor en lugar de la contraseña.
class ClavesMaestras {
  final SecretKey claveCifrado;
  final List<int> huellaAcceso;

  const ClavesMaestras(this.claveCifrado, this.huellaAcceso);
}

// Todo el cifrado de extremo a extremo de la sincronización.
// - Contraseña → Argon2id → HKDF: clave de cifrado + huella de acceso.
// - Cada usuario tiene un par X25519; la privada viaja cifrada con su clave de cifrado.
// - Cada bóveda tiene una clave aleatoria; a cada miembro le llega en un "sobre" para su clave pública.
// - Los datos van con XChaCha20-Poly1305 (nonce aleatorio de 24 bytes, sin riesgo de repetirlo).
// Formato de todo lo cifrado: [versión][nonce][texto cifrado][MAC]; el sobre añade la clave efímera.
class CifradoSincronizacion {
  static final Xchacha20 _aead = Xchacha20.poly1305Aead();
  static final X25519 _x25519 = X25519();
  static final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: AppNumbers.bytesClave);
  static const int _bytesNonce = 24;
  static const int _bytesMac = 16;

  static Uint8List bytesAleatorios(int n) => Uint8List.fromList(SecretKeyData.random(length: n).bytes);

  // --- Contraseña maestra ---

  Future<ClavesMaestras> derivar(String contrasena, ParametrosKdf p) async {
    if (!p.seguros) throw const ExcepcionCifrado(ErrorCifrado.kdfInseguro);
    final argon = Argon2id(
      memory: p.memoriaKiB,
      iterations: p.iteraciones,
      parallelism: p.paralelismo,
      hashLength: AppNumbers.bytesClave,
    );
    final maestra = await argon.deriveKeyFromPassword(password: contrasena, nonce: p.sal);
    final cifrado = await _hkdf.deriveKey(secretKey: maestra, info: utf8.encode(AppStrings.infoClaveCifrado));
    final acceso = await _hkdf.deriveKey(secretKey: maestra, info: utf8.encode(AppStrings.infoHuellaAcceso));
    return ClavesMaestras(cifrado, await acceso.extractBytes());
  }

  // --- Par de claves del usuario ---

  Future<SimpleKeyPair> nuevoParClaves() => _x25519.newKeyPair();

  Future<SimpleKeyPair> parDesdePrivada(List<int> privada) => _x25519.newKeyPairFromSeed(privada);

  Future<List<int>> clavePublica(SimpleKeyPair par) async => (await par.extractPublicKey()).bytes;

  Future<List<int>> clavePrivada(SimpleKeyPair par) => par.extractPrivateKeyBytes();

  // --- Cifrado simétrico (datos de la bóveda y clave privada) ---

  Future<SecretKey> nuevaClave() => _aead.newSecretKey();

  SecretKey claveDesdeBytes(List<int> bytes) => SecretKey(bytes);

  Future<Uint8List> cifrar(List<int> datos, SecretKey clave) async {
    final caja = await _aead.encrypt(datos, secretKey: clave);
    return Uint8List.fromList([AppNumbers.versionFormatoCifrado, ...caja.nonce, ...caja.cipherText, ...caja.mac.bytes]);
  }

  Future<Uint8List> descifrar(List<int> paquete, SecretKey clave) async {
    if (paquete.length < 1 + _bytesNonce + _bytesMac || paquete.first != AppNumbers.versionFormatoCifrado) {
      throw const ExcepcionCifrado(ErrorCifrado.datosDanados);
    }
    final caja = SecretBox(
      paquete.sublist(1 + _bytesNonce, paquete.length - _bytesMac),
      nonce: paquete.sublist(1, 1 + _bytesNonce),
      mac: Mac(paquete.sublist(paquete.length - _bytesMac)),
    );
    try {
      return Uint8List.fromList(await _aead.decrypt(caja, secretKey: clave));
    } on SecretBoxAuthenticationError {
      throw const ExcepcionCifrado(ErrorCifrado.datosDanados);
    }
  }

  // --- Sobres: compartir la clave de una bóveda con la clave pública de otro usuario ---

  Future<SecretKey> _claveSobre(
    SimpleKeyPair propio,
    List<int> publicaOtro,
    List<int> efimera,
    List<int> destino,
  ) async {
    final compartido = await _x25519.sharedSecretKey(
      keyPair: propio,
      remotePublicKey: SimplePublicKey(publicaOtro, type: KeyPairType.x25519),
    );
    // La clave efímera y la del destinatario entran en la derivación para atar el sobre a ese destinatario
    return _hkdf.deriveKey(secretKey: compartido, info: [...utf8.encode(AppStrings.infoSobre), ...efimera, ...destino]);
  }

  Future<Uint8List> sellarPara(List<int> datos, List<int> publicaDestino) async {
    final efimero = await _x25519.newKeyPair();
    final efimera = await clavePublica(efimero);
    final clave = await _claveSobre(efimero, publicaDestino, efimera, publicaDestino);
    final cifrado = await cifrar(datos, clave);
    return Uint8List.fromList([AppNumbers.versionFormatoCifrado, ...efimera, ...cifrado]);
  }

  Future<Uint8List> abrirSobre(List<int> sobre, SimpleKeyPair propio) async {
    const bytesPublica = AppNumbers.bytesClave;
    if (sobre.length < 1 + bytesPublica || sobre.first != AppNumbers.versionFormatoCifrado) {
      throw const ExcepcionCifrado(ErrorCifrado.datosDanados);
    }
    final efimera = sobre.sublist(1, 1 + bytesPublica);
    final clave = await _claveSobre(propio, efimera, efimera, await clavePublica(propio));
    return descifrar(sobre.sublist(1 + bytesPublica), clave);
  }

  // Huella legible de una clave pública (p. ej. "3F2A 91C0 …") para comprobar en persona,
  // antes de compartir, que el servidor no ha cambiado la clave de la otra persona por otra.
  static Future<String> huellaClavePublica(List<int> publica) async {
    final hash = await Sha256().hash(publica);
    final hex = hash.bytes.take(16).map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
    return [for (var i = 0; i < hex.length; i += 4) hex.substring(i, i + 4)].join(' ');
  }
}
