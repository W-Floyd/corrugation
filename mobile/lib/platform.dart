/// What differs between a browser and everywhere else.
library;

export 'platform_io.dart' if (dart.library.js_interop) 'platform_web.dart';
