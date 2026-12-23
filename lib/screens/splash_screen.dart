import 'dart:async';
import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import 'home_screen.dart';
import 'welcome_screen.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _entryCtrl;
  late final AnimationController _engineCtrl;

  late final Animation<double> _fadeAnim;
  late final Animation<double> _scaleAnim;
  late final Animation<Offset> _vehicleSlideAnim;
  late final Animation<double> _roadProgressAnim;

  @override
  void initState() {
    super.initState();

    // Animasi utama masuknya logo kendaraan & teks (1.1 detik)
    _entryCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );

    // Animasi getaran halus mesin motor & garis jalan berulang
    _engineCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    )..repeat(reverse: true);

    _fadeAnim = CurvedAnimation(
      parent: _entryCtrl,
      curve: const Interval(0.0, 0.75, curve: Curves.easeOut),
    );

    _scaleAnim = Tween<double>(begin: 0.82, end: 1.0).animate(
      CurvedAnimation(
        parent: _entryCtrl,
        curve: const Interval(0.0, 0.75, curve: Curves.easeOutBack),
      ),
    );

    _vehicleSlideAnim = Tween<Offset>(
      begin: const Offset(-0.45, 0.0),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _entryCtrl,
        curve: const Interval(0.05, 0.85, curve: Curves.easeOutCubic),
      ),
    );

    _roadProgressAnim = CurvedAnimation(
      parent: _entryCtrl,
      curve: const Interval(0.25, 1.0, curve: Curves.easeInOut),
    );

    _entryCtrl.forward();
    _navigateNext();
  }

  Future<void> _navigateNext() async {
    // Tunggu animasi tampil selama 2.2 detik sambil cek sesi login
    final results = await Future.wait([
      Future.delayed(const Duration(milliseconds: 2200)),
      ApiService.getToken(),
    ]);

    if (!mounted) return;
    final token = results[1] as String?;
    final nextScreen =
        (token != null && token.isNotEmpty) ? const HomeScreen() : const WelcomeScreen();

    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 450),
        pageBuilder: (_, __, ___) => nextScreen,
        transitionsBuilder: (_, animation, __, child) {
          return FadeTransition(opacity: animation, child: child);
        },
      ),
    );
  }

  @override
  void dispose() {
    _entryCtrl.dispose();
    _engineCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.primary,
      body: SafeArea(
        child: Center(
          child: FadeTransition(
            opacity: _fadeAnim,
            child: ScaleTransition(
              scale: _scaleAnim,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Container Lingkaran Logo Kendaraan Kurir
                  Container(
                    width: 112,
                    height: 112,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.35),
                        width: 4,
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black26,
                          blurRadius: 18,
                          offset: Offset(0, 8),
                        ),
                      ],
                    ),
                    child: ClipOval(
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          // Garis aspal bergerak di bagian bawah lingkaran
                          Positioned(
                            bottom: 24,
                            child: AnimatedBuilder(
                              animation: _engineCtrl,
                              builder: (_, __) {
                                return Transform.translate(
                                  offset: Offset(-6 * _engineCtrl.value, 0),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: List.generate(
                                      4,
                                      (_) => Container(
                                        width: 12,
                                        height: 2.5,
                                        margin: const EdgeInsets.symmetric(horizontal: 3),
                                        decoration: BoxDecoration(
                                          color: AppColors.primary.withValues(alpha: 0.35),
                                          borderRadius: BorderRadius.circular(2),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          // Ikon Kendaraan Kurir (Motor) dengan animasi melaju & getar halus
                          SlideTransition(
                            position: _vehicleSlideAnim,
                            child: AnimatedBuilder(
                              animation: _engineCtrl,
                              builder: (_, child) {
                                return Transform.translate(
                                  offset: Offset(0, -1.8 * _engineCtrl.value),
                                  child: child,
                                );
                              },
                              child: const Padding(
                                padding: EdgeInsets.only(bottom: 6),
                                child: Icon(
                                  Icons.two_wheeler_rounded,
                                  size: 56,
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 22),

                  // Judul Brand KebunKita Kurir
                  const Text(
                    'KebunKita Kurir',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Mitra Pengantaran Tanaman & Bibit Segar',
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.white.withValues(alpha: 0.88),
                    ),
                  ),

                  const SizedBox(height: 28),

                  // Indikator jalur progres tipis
                  SizedBox(
                    width: 140,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: AnimatedBuilder(
                        animation: _roadProgressAnim,
                        builder: (_, __) {
                          return LinearProgressIndicator(
                            value: _roadProgressAnim.value,
                            minHeight: 3,
                            backgroundColor: Colors.white.withValues(alpha: 0.25),
                            valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}