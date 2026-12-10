class AppNumbers {
  // Timeouts (en segundos)
  static const int timeoutAPI = 8;
  static const int timeoutLargo = 15;
  static const int reintentos = 3;
  static const int delayReintento = 2; // segundos

  // Tamaños de UI
  static const double anchoBotonCategoria = 72;
  static const double altoBotonCategoria = 85;
  static const double radiusIconoCategoria = 26;
  static const double tamanoIconoCategoria = 24;
  static const double paddingStandard = 16;
  static const double paddingLargo = 24;
  static const double paddingCorto = 8;
  static const double paddingMedio = 12;

  // Barra superior: altura y tamaño común de los selectores centrados (Inversión, Presupuesto y Ahorro)
  static const double alturaBarraSuperior = 62;
  static const double altoSelectorBarra = 36;
  static const double anchoSelectorBarra = 240;

  // Velocidad (px/s) a partir de la cual un deslizamiento en la franja de botones cambia de pestaña
  static const double velocidadCambioPestana = 300;
  static const double tamanoBotonFlotante = 78.75; // Botones + / −: 87.5 reducido un 10%
  static const double tamanoIconoBotonFlotante = 33.75; // Icono: 37.5 reducido un 10%

  // Tamaños de fuente
  static const double fontSizeTitulo = 24;
  static const double fontSizeSaldo = 48;
  static const double fontSizePequeno = 11;
  static const double fontSizeNormal = 14;
  static const double fontSizeSubtitulo = 16;
  static const double fontSizeDetalle = 12; // Estados y notas bajo una cifra
  static const double fontSizeAyuda = 13; // Textos de ayuda bajo un título
  static const double fontSizeTituloSeccion = 18;

  // Valores de UI
  static const int maxCategoriasDefault = 8;
  static const int flexMultiplier = 1000; // para cálculos de flex en barras
  static const double radiusStandard = 8;
  static const double alturaBarra = 16;

  // Divisores de dinero
  static const int centimosEnEuro = 100;

  // Transparencias
  static const double opacityLigera = 0.1;
  static const double opacityMedia = 0.2;
  static const double opacityAlt = 0.5;
  // Tutorial: oscurecido del resto de la pantalla y hueco alrededor de lo que se explica
  static const double opacidadTutorial = 0.78;
  static const double margenFocoTutorial = 8;
  static const double radioFocoTutorial = 16;
  static const double anchoMaximoTarjetaTutorial = 420;
  static const int msAnimacionTutorial = 250;
  static const int msEsperaObjetivoTutorial = 2000; // Lo que se espera a que aparezca lo que se va a señalar
  static const int msEsperaPrimerObjetivoTutorial = 8000; // Al abrir la app los datos tardan más en pintarse

  // Cifrado de la sincronización. La app no acepta parámetros de Argon2id más débiles que estos
  // aunque el servidor los proponga (un servidor malicioso podría bajarlos para adivinar la contraseña).
  static const int kdfMemoriaKiB = 65536;
  static const int kdfIteraciones = 3;
  static const int kdfParalelismo = 1;
  static const int kdfMemoriaMinimaKiB = 19456; // mínimo de OWASP para Argon2id
  static const int kdfIteracionesMinimas = 2;
  static const int bytesSal = 16;
  static const int bytesClave = 32;
  static const int versionFormatoCifrado = 1;
  static const int longitudMinimaContrasenaMaestra = 10;
  // Paquetes de cambios: el servidor admite hasta 500 por envío y 1 MB cada uno
  static const int filasPorPaquete = 200;
  static const int maxPaquetesPorEnvio = 500;
  // Tras tantos cambios sin instantánea, el móvil sube una copia completa para que el historial no crezca
  static const int cambiosParaInstantanea = 1000;
  static const int segundosEsperaServidor = 30;
  static const int minutosEntreSincronizaciones = 2;
}
