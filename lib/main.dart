import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'firebase_options.dart';
import 'screens/splash_screen.dart';
import 'theme/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (_) {}

  runApp(const KebunKitaKurirApp());
}

class KebunKitaKurirApp extends StatelessWidget {
  const KebunKitaKurirApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KebunKita Kurir',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      home: const SplashScreen(),
    );
  }
}