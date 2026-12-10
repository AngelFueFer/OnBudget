import 'package:presupuesto_familiar/constants/catalogo_bancos.dart';
import 'package:presupuesto_familiar/servicios/detector_tarjetas.dart';
import 'package:presupuesto_familiar/servicios/importador_csv.dart';

// Pago leído de la notificación de una app bancaria, pendiente de que el usuario lo confirme.
class PagoDetectado {
  final DateTime fecha;
  final double importe;
  final String comercio;
  final String bancoId;
  final String? ultimos4;
  // Dinero que entra (Bizum o transferencia recibida, devolución): se propone como ingreso
  final bool esIngreso;

  const PagoDetectado({
    required this.fecha,
    required this.importe,
    required this.comercio,
    required this.bancoId,
    this.ultimos4,
    this.esIngreso = false,
  });

  // Una app puede repetir la misma notificación: mismo minuto, importe y comercio = mismo pago.
  // Los gastos conservan la clave de siempre para reconocer los ya guardados.
  String get clave =>
      '$bancoId|${fecha.toIso8601String().substring(0, 16)}|${importe.toStringAsFixed(2)}|${comercio.toLowerCase()}'
      '${esIngreso ? '|+' : ''}';

  int get centimos => (importe * 100).round();

  // La misma notificación vuelta a publicar (o actualizada) unos minutos después
  static const Duration margenRepetida = Duration(minutes: 5);

  bool mismoPago(PagoDetectado otro) =>
      bancoId == otro.bancoId &&
      esIngreso == otro.esIngreso &&
      centimos == otro.centimos &&
      comercio.trim().toLowerCase() == otro.comercio.trim().toLowerCase() &&
      fecha.difference(otro.fecha).abs() <= margenRepetida;

  Map<String, dynamic> toJson() => {
        'fecha': fecha.toIso8601String(),
        'importe': importe,
        'comercio': comercio,
        'bancoId': bancoId,
        if (ultimos4 != null) 'ultimos4': ultimos4,
        if (esIngreso) 'ingreso': true,
      };

  factory PagoDetectado.fromJson(Map<String, dynamic> json) => PagoDetectado(
        fecha: DateTime.parse(json['fecha']),
        importe: (json['importe'] as num).toDouble(),
        comercio: json['comercio'],
        bancoId: json['bancoId'],
        ultimos4: json['ultimos4'],
        esIngreso: json['ingreso'] == true,
      );
}

// Detecta pagos en las notificaciones de las apps bancarias del catálogo y de las apps de pago (PayPal…).
// Ej.: "Compra de 12,50 € en MERCADONA con tarjeta ••1234", "Paid €4.50 at Starbucks",
// "Has pagado 10,00 € a Amazon", "Has enviado un Bizum de 15,00 € a Ana".
//
// EXPERIMENTAL: los bancos no publican el formato de sus notificaciones y cambia según versión e idioma.
// Los gastos se proponen como gasto; el dinero que entra (Bizum o transferencia recibida, devolución,
// nómina) como ingreso. Operaciones rechazadas, avisos de saldo y operaciones de bolsa se ignoran.
class DetectorPagos {
  // Apps de pago que no son bancos del catálogo: paquete de Android -> nombre
  static const Map<String, String> appsPago = {
    'com.paypal.android.p2pmobile': 'PayPal',
    'com.imaginecurve.curve.prod': 'Curve',
    'com.myklarnamobile': 'Klarna',
  };

  // Origen del pago (id y nombre) para un paquete, o null si no se escucha
  static ({String id, String nombre})? origen(String? paquete) {
    final banco = CatalogoBancos.porPaquete(paquete);
    if (banco != null) return (id: banco.id, nombre: banco.nombre);
    final app = appsPago[paquete];
    return app == null ? null : (id: app.toLowerCase(), nombre: app);
  }

  static final RegExp _esPago = RegExp(
    r'compra|pago|cargo|has pagado|has gastado|has enviado|\bbizum\b|\bpaid\b|payment|purchase|\bspent\b|you sent|achat|paiement|zahlung|bezahlt',
    caseSensitive: false,
  );

  // Dinero que entra. "te ha enviado" va aquí antes que "bizum" (que por sí solo se lee como pago).
  static final RegExp _esIngreso = RegExp(
    r'recibid|has recibido|te ha(?:n)? (?:enviado|hecho|pagado|devuelto)|ingreso|abono|devoluci|reembolso|n[oó]mina|'
    r'\breceived\b|sent you|refund|\breçu\b|remboursement|erhalten|gutschrift',
    caseSensitive: false,
  );

  // Ni gasto ni ingreso del presupuesto: operaciones fallidas y de bolsa (planes de inversión, órdenes,
  // reinversión de dividendos), que van en Inversión y no en la Cuenta Mensual
  static final RegExp _ignorar = RegExp(
    r'rechazad|denegad|declined|cancelad|plan de inversi|reinversi|orden de (?:compra|venta)|\bacciones\b|dividend|'
    r'savings plan|sparplan|\border\b|ejecutad',
    caseSensitive: false,
  );

  static const String _numero = r'(\d{1,3}(?:[.,\s]\d{3})*(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?)';
  static final RegExp _importe = RegExp('(?:(?:€|EUR)\\s?$_numero)|(?:$_numero\\s?(?:€|EUR|euros?))', caseSensitive: false);

  // "terminada en 1234 en MERCADONA": un número suelto no es un comercio, se busca el siguiente "en"
  static final RegExp _comercio = RegExp(
    r"\b(?:en|at|in|chez|bei)\s+(?!\d+\b)([A-Za-zÀ-ÿ0-9&'.\-*][A-Za-zÀ-ÿ0-9&'.\-* ]{1,40}?)(?=\s+(?:con|with|el|on|le|am|mit|por|using|avec)\b|\s*[,;:!(]|\.\s|\.$|\s*$)",
    caseSensitive: false,
  );

  // Destinatario justo después del importe: "10,00 € a Amazon", "€10.00 EUR to John"
  static final RegExp _destinatario = RegExp(
    r"(?:€|EUR|euros?)\s+(?:EUR\s+)?(?:a|to|à|an)\s+([A-Za-zÀ-ÿ0-9&'.\-*][A-Za-zÀ-ÿ0-9&'.\-* ]{1,40}?)(?=\s+(?:con|with|el|on|le|am|mit|por|using|avec|desde|from)\b|\s*[,;:!(]|\.\s|\.$|\s*$)",
    caseSensitive: false,
  );

  // Recibos domiciliados: "Cargo de 45,20 € del recibo de IBERDROLA"
  static final RegExp _emisorRecibo = RegExp(
    r"\b(?:recibo|domiciliaci[oó]n|adeudo)\s+(?:de\s+|del\s+)?([A-Za-zÀ-ÿ][A-Za-zÀ-ÿ0-9&'.\-* ]{1,40}?)(?=\s+(?:con|por|el)\b|\s*[,;:!(]|\.\s|\.$|\s*$)",
    caseSensitive: false,
  );

  // Importe con signo menos ("-12,50 € bei REWE"): las apps que no dicen "compra" lo marcan así
  static final RegExp _importeNegativo = RegExp('(?:^|[\\s(])[-−–]\\s?(?:€|EUR)?\\s?\\d');

  static final RegExp _avisoSaldo = RegExp(r'saldo|balance|kontostand|solde', caseSensitive: false);

  // Palabras que, justo antes de un importe, dicen que ese importe es el saldo y no el pago
  static final RegExp _antesDeSaldo = RegExp(
    r'(?:saldo|balance|disponible|available|kontostand|solde)[^.;\d]{0,25}$',
    caseSensitive: false,
  );

  // Remitente de un ingreso, justo después del importe: "15,00 € de Ana", "€4.50 from Amazon"
  static final RegExp _remitente = RegExp(
    r"^\s*(?:€|EUR|euros?)?\s*(?:de|from|von)\s+([A-Za-zÀ-ÿ][A-Za-zÀ-ÿ0-9&'.\-* ]{1,40}?)(?=\s+(?:por|con|a|en|via|vía)\b|\s*[,;:!(]|\.\s|\.$|\s*$)",
    caseSensitive: false,
  );
  static final RegExp _remitenteDelante = RegExp(
    r"^([A-Za-zÀ-ÿ][A-Za-zÀ-ÿ'.\- ]{1,40}?)\s+te ha(?:n)? (?:enviado|hecho|pagado)",
    caseSensitive: false,
  );

  // Primer importe del texto que no sea el saldo ("Saldo disponible 1.000 €. Compra de 12,50 €")
  static RegExpMatch? _primerImporte(String contenido) {
    for (final m in _importe.allMatches(contenido)) {
      if (!_antesDeSaldo.hasMatch(contenido.substring(0, m.start))) return m;
    }
    return null;
  }

  static PagoDetectado? detectar(String? paquete, String? titulo, String? texto, {DateTime? ahora}) {
    final origen = DetectorPagos.origen(paquete);
    if (origen == null) return null;
    final contenido = '${titulo ?? ''} ${texto ?? ''}'.trim();
    if (_ignorar.hasMatch(contenido)) return null;
    final esIngreso = _esIngreso.hasMatch(contenido);
    // Un aviso de saldo en negativo ("Tu saldo es -50,00 €") no es un pago
    final porSigno = _importeNegativo.hasMatch(contenido) && !_avisoSaldo.hasMatch(contenido);
    if (!esIngreso && !_esPago.hasMatch(contenido) && !porSigno) return null;

    // Si el único importe es el saldo ("Saldo tras el cargo: 980 €"), no hay pago que proponer
    final coincidencia = _primerImporte(contenido);
    if (coincidencia == null) return null;
    final importe = ImportadorCsv.leerNumero(coincidencia.group(1) ?? coincidencia.group(2)!);
    if (importe == null || importe <= 0) return null;

    if (esIngreso) {
      final cuerpo = (texto ?? '').trim();
      final tituloLimpio = titulo?.trim() ?? '';
      final remitente = _remitente.firstMatch(contenido.substring(coincidencia.end))?.group(1)?.trim() ??
          _remitenteDelante.firstMatch(cuerpo)?.group(1)?.trim() ??
          _remitenteDelante.firstMatch(tituloLimpio)?.group(1)?.trim() ??
          _comercio.firstMatch(contenido)?.group(1)?.trim();
      return PagoDetectado(
        fecha: ahora ?? DateTime.now(),
        importe: importe,
        comercio: remitente ?? origen.nombre,
        bancoId: origen.id,
        esIngreso: true,
      );
    }

    var comercio = _comercio.firstMatch(texto ?? '')?.group(1)?.trim() ??
        _comercio.firstMatch(contenido)?.group(1)?.trim() ??
        _destinatario.firstMatch(contenido)?.group(1)?.trim();
    // "en tu tarjeta" / "in your account" no son comercios
    if (comercio != null && RegExp(r'^(tu|su|your|votre|deine?)\b', caseSensitive: false).hasMatch(comercio)) comercio = null;
    comercio ??= _emisorRecibo.firstMatch(contenido)?.group(1)?.trim();
    // "MERCADONA 12,50 €" con el título "Compra con tarjeta": lo que queda del texto sin el importe
    final restoTexto = (texto ?? '').replaceAll(_importe, '').replaceAll(RegExp(r'[-−–]'), '').trim();
    if (comercio == null &&
        restoTexto.length >= 2 &&
        restoTexto.length <= 40 &&
        RegExp(r'[A-Za-zÀ-ÿ]').hasMatch(restoTexto) &&
        !_esPago.hasMatch(restoTexto) &&
        !RegExp(r'\d{4}').hasMatch(restoTexto)) {
      comercio = restoTexto;
    }
    // Sin comercio en el texto, el título suele serlo (ej. Revolut: título "Starbucks")
    final tituloLimpio = titulo?.trim() ?? '';
    if (comercio == null && tituloLimpio.isNotEmpty && !_esPago.hasMatch(tituloLimpio) && !_importe.hasMatch(tituloLimpio)) {
      comercio = tituloLimpio;
    }

    return PagoDetectado(
      fecha: ahora ?? DateTime.now(),
      importe: importe,
      comercio: comercio ?? origen.nombre,
      bancoId: origen.id,
      ultimos4: DetectorTarjetas.ultimosDigitos(contenido),
    );
  }
}
