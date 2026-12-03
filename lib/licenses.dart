import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

void registerAppLicenses() {
  LicenseRegistry.addLicense(() async* {
    final notice = await rootBundle.loadString('NOTICE');
    final license = await rootBundle.loadString('LICENSE');
    yield LicenseEntryWithLineBreaks(['Bridge Mobile'], '$notice\n\n$license');
    for (final name in ['ibmplexsans', 'ibmplexmono']) {
      yield LicenseEntryWithLineBreaks([
        'IBM Plex',
      ], await rootBundle.loadString('assets/fonts/$name-OFL.txt'));
    }
    final vnt = await rootBundle.loadString(
      'third_party/bridge-vnt/vendor/vnt-core/LICENSE',
    );
    yield LicenseEntryWithLineBreaks(['VNT application core 2.0.11'], vnt);
  });
}
