// Frena los intentos de adivinar la contraseña: tras N fallos desde la misma IP en la ventana,
// se rechazan más intentos hasta que pase el tiempo. En memoria: se reinicia con el servidor.
class LimitadorIntentos {
  final int maximo;
  final Duration ventana;
  final DateTime Function() ahora;
  // Tope de claves (IPs o usuarios) recordadas, para que un ataque desde muchas IPs no llene la memoria
  final int maxClaves;
  final Map<String, List<DateTime>> _fallos = {};

  LimitadorIntentos({required this.maximo, required this.ventana, DateTime Function()? ahora, this.maxClaves = 10000})
    : ahora = ahora ?? DateTime.now;

  bool bloqueado(String clave) => _recientes(clave).length >= maximo;

  void registrarFallo(String clave) {
    if (!_fallos.containsKey(clave) && _fallos.length >= maxClaves) _hacerSitio();
    _fallos.putIfAbsent(clave, () => []).add(ahora());
  }

  int get clavesRecordadas => _fallos.length;

  // Primero se olvidan los fallos caducados; si no basta, los más antiguos (el mapa conserva el orden de alta)
  void _hacerSitio() {
    for (final clave in _fallos.keys.toList()) {
      _recientes(clave);
    }
    while (_fallos.length >= maxClaves) {
      _fallos.remove(_fallos.keys.first);
    }
  }

  void limpiar(String clave) => _fallos.remove(clave);

  List<DateTime> _recientes(String clave) {
    final lista = _fallos[clave];
    if (lista == null) return const [];
    final limite = ahora().subtract(ventana);
    lista.removeWhere((t) => t.isBefore(limite));
    if (lista.isEmpty) _fallos.remove(clave);
    return lista;
  }
}
