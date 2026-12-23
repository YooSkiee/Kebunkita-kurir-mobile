import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import 'delivery_detail_screen.dart';
import 'welcome_screen.dart';

typedef OrderMap = Map<String, dynamic>;
typedef OrderList = List<OrderMap>;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const String _incomeNotesKey = 'kebunkita_kurir_income_notes_v1';

  int _tabIndex = 0;
  bool _loading = true;
  String _searchQuery = '';
  String _orderFilter = 'all';
  String _incomeSourceFilter = 'all';

  OrderMap _user = {};
  OrderMap _stats = {
    'completed_count': 0,
    'total_earnings': 0,
    'active_count': 0,
  };
  OrderList _availableOrders = [];
  OrderList _myOrders = [];
  OrderList _manualIncomeNotes = [];

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  String get _verificationStatus {
    final raw = (
      _user['verification_status'] ??
      _user['courier_status'] ??
      _user['approval_status'] ??
      ''
    ).toString().trim().toLowerCase();

    if (raw.isEmpty) {
      final verifiedFlag = _user['is_verified'] ?? _user['verified'];
      if (verifiedFlag == true || verifiedFlag == 1 || verifiedFlag == '1') {
        return 'approved';
      }
      final isOnline = _user['is_online'] == true || _user['is_online'] == 1;
      if (isOnline) return 'approved';
      return 'pending';
    }

    if (raw == 'approved' ||
        raw == 'verified' ||
        raw == 'active' ||
        raw == 'disetujui') {
      return 'approved';
    }
    if (raw == 'rejected' || raw == 'ditolak') {
      return 'rejected';
    }
    return 'pending';
  }

  bool get _isApproved => _verificationStatus == 'approved';

  bool get _isRejected => _verificationStatus == 'rejected';

  String get _resolvedPhotoUrl {
    final raw = (_user['photo_url'] ?? '').toString().trim();
    if (raw.isEmpty) return '';
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      return raw;
    }
    final cleanBase = ApiService.baseUrl.replaceFirst(RegExp(r'/api/?$'), '');
    final fileName = raw.split('/').last;
    return '$cleanBase/api/courier-photos/$fileName';
  }

  Future<void> _loadManualIncomeNotes() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_incomeNotesKey);
    if (raw == null || raw.isEmpty) {
      _manualIncomeNotes = [];
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        _manualIncomeNotes = decoded
            .whereType()
            .map((e) => OrderMap.from(e))
            .where((e) => e['type'] != 'expense')
            .toList();
      }
    } catch (_) {
      _manualIncomeNotes = [];
    }
  }

  Future<void> _saveManualIncomeNotes() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_incomeNotesKey, jsonEncode(_manualIncomeNotes));
  }

  OrderMap? _extractUserMap(dynamic rawRes) {
    if (rawRes is! Map) return null;
    final map = OrderMap.from(rawRes);

    if (map['user'] is Map) {
      return OrderMap.from(map['user']);
    }
    if (map['data'] is Map) {
      final dataMap = OrderMap.from(map['data']);
      if (dataMap['user'] is Map) {
        return OrderMap.from(dataMap['user']);
      }
      if (dataMap.containsKey('verification_status') ||
          dataMap.containsKey('email') ||
          dataMap.containsKey('is_online')) {
        return dataMap;
      }
    }
    if (map.containsKey('verification_status') ||
        map.containsKey('email') ||
        map.containsKey('is_online')) {
      return map;
    }
    return null;
  }

  Future<void> _loadAll() async {
    final isInitialLoad = _user.isEmpty;
    if (isInitialLoad) {
      setState(() => _loading = true);
    }

    final savedUser = await ApiService.getSavedUser();
    if (savedUser != null && _user.isEmpty) {
      _user = OrderMap.from(savedUser);
    }

    await _loadManualIncomeNotes();

    final results = await Future.wait([
      ApiService.getProfile(),
      ApiService.getAvailableDeliveries(),
      ApiService.getMyDeliveries(),
    ]);

    if (!mounted) return;
    setState(() {
      final profileRes = results[0];
      final parsedUser = _extractUserMap(profileRes);
      if (parsedUser != null) {
        _user = {
          ..._user,
          ...parsedUser,
        };
      }

      if (profileRes['stats'] is Map) {
        _stats = OrderMap.from(profileRes['stats']);
      } else if (profileRes['data'] is Map &&
          (profileRes['data'] as Map)['stats'] is Map) {
        _stats = OrderMap.from((profileRes['data'] as Map)['stats']);
      }
    
      final availRes = results[1];
      if (availRes['success'] == true && availRes['deliveries'] is List) {
        _availableOrders = OrderList.from(
          (availRes['deliveries'] as List).map((e) => OrderMap.from(e)),
        );
      } else {
        _availableOrders = [];
      }

      final myRes = results[2];
      if (myRes['success'] == true && myRes['deliveries'] is List) {
        _myOrders = OrderList.from(
          (myRes['deliveries'] as List).map((e) => OrderMap.from(e)),
        );
      }
      _loading = false;
    });
  }

  Future<void> _toggleOnline() async {
    if (!_isApproved) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isRejected
                ? 'Pengajuan mitra kurir Anda ditolak oleh Admin KebunKita.'
                : 'Akun Anda masih menunggu verifikasi Admin KebunKita sebelum dapat diaktifkan.',
          ),
          backgroundColor: _isRejected ? AppColors.danger : AppColors.warningText,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final res = await ApiService.toggleOnline();
    if (!mounted) return;
    if (res['success'] == true) {
      setState(() {
        _user['is_online'] = res['is_online'];
        _user['verification_status'] = 'approved';
      });
      await _loadAll();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res['message']?.toString() ?? 'Gagal mengubah status kurir.'),
          backgroundColor: AppColors.danger,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _openDetail(OrderMap delivery) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => DeliveryDetailScreen(delivery: delivery)),
    );
    await _loadAll();
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Text(
          'Keluar dari Akun?',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        content: const Text(
          'Anda perlu masuk kembali menggunakan email dan kata sandi untuk menerima pengantaran KebunKita.',
          style: TextStyle(fontSize: 13, color: AppColors.textSecondary, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal', style: TextStyle(color: AppColors.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Ya, Keluar'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await _logout();
    }
  }

  Future<void> _logout() async {
    await ApiService.logout();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const WelcomeScreen()),
      (_) => false,
    );
  }

  OrderList get _allCombinedOrders {
    final map = <dynamic, OrderMap>{};
    for (final o in _myOrders) {
      map[o['id']] = o;
    }
    for (final o in _availableOrders) {
      map.putIfAbsent(o['id'], () => o);
    }
    return map.values.toList();
  }

  String _formatInvoiceLabel(dynamic rawExternalId) {
    if (rawExternalId == null) return '';
    final raw = rawExternalId.toString().trim();
    if (raw.isEmpty) return '';
    if (raw.toUpperCase().startsWith('INV-')) return raw;
    return 'INV-KK-${raw.padLeft(4, '0')}';
  }

  String _formatShortDate(String? iso) {
    if (iso == null || iso.trim().isEmpty) return 'Terbaru';
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'Mei',
      'Jun',
      'Jul',
      'Agu',
      'Sep',
      'Okt',
      'Nov',
      'Des',
    ];
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.day} ${months[dt.month - 1]} ${dt.year} • $hh:$mm';
  }

  Widget _buildCourierAvatar({
    required String name,
    required double size,
    double borderRadius = 10,
    double fontSize = 18,
  }) {
    final photoUrl = _resolvedPhotoUrl;
    final initial = name.isNotEmpty ? name[0].toUpperCase() : 'K';

    Widget fallbackWidget() {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppColors.primarySoft,
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(color: AppColors.primaryBorder),
        ),
        alignment: Alignment.center,
        child: Text(
          initial,
          style: TextStyle(
            color: AppColors.primary,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    if (photoUrl.isEmpty) {
      return fallbackWidget();
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Image.network(
        photoUrl,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => fallbackWidget(),
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return fallbackWidget();
        },
      ),
    );
  }

  void _showFullPhotoDialog(String name) {
    final photoUrl = _resolvedPhotoUrl;
    if (photoUrl.isEmpty) return;

    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Foto Profil • $name',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded, size: 20),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 360),
                  child: Image.network(
                    photoUrl,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Foto tidak dapat dimuat dari server.',
                        style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAddIncomeNoteSheet() async {
    String selectedCategory = 'Tip Pembeli';
    final titleCtrl = TextEditingController();
    final amountCtrl = TextEditingController();

    const categories = [
      'Tip Pembeli',
      'Bonus Pengantaran',
      'Uang Tunai Tambahan',
      'Lainnya',
    ];

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Padding(
              padding: EdgeInsets.fromLTRB(
                18,
                16,
                18,
                MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppColors.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Catat Pemasukan Tambahan',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  const Text(
                    'Tambahkan catatan tip atau bonus di luar ongkir sistem.',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: categories.map((cat) {
                      final active = selectedCategory == cat;
                      return ChoiceChip(
                        label: Text(cat),
                        selected: active,
                        onSelected: (_) => setModalState(() => selectedCategory = cat),
                        selectedColor: AppColors.primarySoft,
                        backgroundColor: AppColors.surfaceHeader,
                        labelStyle: TextStyle(
                          fontSize: 11.5,
                          fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                          color: active ? AppColors.primary : AppColors.textSecondary,
                        ),
                        side: BorderSide(
                          color: active ? AppColors.primary : AppColors.border,
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountCtrl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    decoration: InputDecoration(
                      labelText: 'Nominal Pemasukan (Rp)',
                      hintText: 'Contoh: 10000',
                      prefixText: 'Rp ',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: titleCtrl,
                    style: const TextStyle(fontSize: 13.5),
                    decoration: InputDecoration(
                      labelText: 'Catatan singkat (opsional)',
                      hintText: 'Contoh: Tip pembeli di Jl. Cemara',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: ElevatedButton(
                      onPressed: () async {
                        final cleaned = amountCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
                        final amount = double.tryParse(cleaned) ?? 0;
                        if (amount <= 0) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Masukkan nominal yang valid.'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                          return;
                        }

                        final noteTitle = titleCtrl.text.trim().isNotEmpty
                            ? titleCtrl.text.trim()
                            : selectedCategory;

                        setState(() {
                          _manualIncomeNotes.insert(0, {
                            'id': DateTime.now().millisecondsSinceEpoch.toString(),
                            'type': 'income',
                            'source': 'manual',
                            'category': selectedCategory,
                            'title': noteTitle,
                            'amount': amount,
                            'created_at': DateTime.now().toIso8601String(),
                          });
                        });
                        await _saveManualIncomeNotes();
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: const Text(
                        'Simpan Pemasukan',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeCount = _myOrders
        .where((o) => o['status'] == 'picking_up' || o['status'] == 'delivering')
        .length;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(
        children: [
          _buildWebStyleHeader(),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: _loading
                    ? const Center(
                        child: CircularProgressIndicator(color: AppColors.primary),
                      )
                    : RefreshIndicator(
                        color: AppColors.primary,
                        onRefresh: _loadAll,
                        child: IndexedStack(
                          index: _tabIndex,
                          children: [
                            _buildHomeTab(),
                            _buildOrdersTab(),
                            _buildWalletTab(),
                            _buildProfileTab(),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(top: BorderSide(color: AppColors.border)),
        ),
        child: BottomNavigationBar(
          currentIndex: _tabIndex,
          onTap: (i) => setState(() => _tabIndex = i),
          type: BottomNavigationBarType.fixed,
          backgroundColor: AppColors.surface,
          selectedItemColor: AppColors.primary,
          unselectedItemColor: AppColors.textMuted,
          selectedFontSize: 11.5,
          unselectedFontSize: 11.5,
          selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600),
          elevation: 0,
          items: [
            const BottomNavigationBarItem(
              icon: Icon(Icons.home_outlined, size: 22),
              activeIcon: Icon(Icons.home_rounded, size: 22),
              label: 'Beranda',
            ),
            BottomNavigationBarItem(
              icon: Badge(
                isLabelVisible: activeCount > 0,
                backgroundColor: AppColors.primary,
                label: Text('$activeCount', style: const TextStyle(fontSize: 10)),
                child: const Icon(Icons.two_wheeler_outlined, size: 22),
              ),
              activeIcon: Badge(
                isLabelVisible: activeCount > 0,
                backgroundColor: AppColors.primary,
                label: Text('$activeCount', style: const TextStyle(fontSize: 10)),
                child: const Icon(Icons.two_wheeler_rounded, size: 22),
              ),
              label: 'Pengantaran',
            ),
            const BottomNavigationBarItem(
              icon: Icon(Icons.account_balance_wallet_outlined, size: 22),
              activeIcon: Icon(Icons.account_balance_wallet_rounded, size: 22),
              label: 'Pendapatan',
            ),
            const BottomNavigationBarItem(
              icon: Icon(Icons.person_outline_rounded, size: 22),
              activeIcon: Icon(Icons.person_rounded, size: 22),
              label: 'Akun',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWebStyleHeader() {
    final isOnline = _isApproved && (_user['is_online'] == true || _user['is_online'] == 1);

    String pillText = isOnline ? 'Online' : 'Offline';
    Color dotColor = isOnline ? const Color(0xFF16A34A) : Colors.white70;
    if (!_isApproved) {
      pillText = _isRejected ? 'Ditolak' : 'Menunggu Verifikasi';
      dotColor = _isRejected ? const Color(0xFFFCA5A5) : const Color(0xFFFCD34D);
    }

    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: AppColors.primary,
        boxShadow: [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Icon(
                      Icons.two_wheeler_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 9),
                  const Text(
                    'KebunKita',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 18.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                  Container(
                    height: 15,
                    width: 1,
                    margin: const EdgeInsets.symmetric(horizontal: 9),
                    color: Colors.white30,
                  ),
                  const Expanded(
                    child: Text(
                      'Kurir Centre',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    onTap: _toggleOnline,
                    borderRadius: BorderRadius.circular(20),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: isOnline ? Colors.white : Colors.white.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: isOnline ? Colors.white : Colors.white38,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: dotColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            pillText,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: isOnline ? AppColors.primary : Colors.white,
                            ),
                          ),
                        ],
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

  Widget _buildHomeTab() {
    final isOnline = _isApproved && (_user['is_online'] == true || _user['is_online'] == 1);
    final fullName = _user['name']?.toString() ?? 'Mitra Kurir';
    final vehicle = _user['vehicle_type']?.toString() ?? 'Motor Box Tanaman';
    final plate = _user['plate_number']?.toString() ?? '-';
    final rejectionReason = _user['rejection_reason']?.toString() ?? '';

    final ongoingOrders = _myOrders
        .where((o) => o['status'] == 'picking_up' || o['status'] == 'delivering')
        .toList();

    final filteredRecent = _allCombinedOrders.where((o) {
      if (_searchQuery.isEmpty) return true;
      final q = _searchQuery.toLowerCase();
      final code = (o['tracking_code'] ?? '').toString().toLowerCase();
      final inv = _formatInvoiceLabel(o['external_order_id']).toLowerCase();
      final drop = (o['dropoff_address'] ?? '').toString().toLowerCase();
      final pick = (o['pickup_address'] ?? '').toString().toLowerCase();
      final shop = (o['shop_name'] ?? '').toString().toLowerCase();
      final buyer = (o['customer_name'] ?? '').toString().toLowerCase();
      return code.contains(q) ||
          inv.contains(q) ||
          drop.contains(q) ||
          pick.contains(q) ||
          shop.contains(q) ||
          buyer.contains(q);
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        if (!_isApproved) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: _isRejected ? const Color(0xFFFEF2F2) : AppColors.warningBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _isRejected ? const Color(0xFFFECACA) : AppColors.warningBorder,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _isRejected ? Icons.cancel_outlined : Icons.verified_user_outlined,
                  color: _isRejected ? AppColors.danger : AppColors.warningText,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isRejected
                            ? 'Pengajuan Mitra Kurir Ditolak'
                            : 'Menunggu Verifikasi Admin KebunKita',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: _isRejected ? AppColors.danger : AppColors.warningText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _isRejected
                            ? (rejectionReason.isNotEmpty
                                ? 'Alasan: $rejectionReason'
                                : 'Data pendaftaran Anda belum memenuhi kriteria mitra kurir KebunKita.')
                            : 'Admin KebunKita sedang meninjau data diri dan armada Anda. Setelah disetujui, akun Anda otomatis muncul di sistem penugasan penjual.',
                        style: TextStyle(
                          fontSize: 12,
                          color: _isRejected ? AppColors.danger : AppColors.warningText,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  onPressed: _loadAll,
                  style: TextButton.styleFrom(
                    foregroundColor: _isRejected ? AppColors.danger : AppColors.warningText,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    'Refresh',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ] else if (!isOnline) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: AppColors.warningBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.warningBorder),
            ),
            child: Row(
              children: [
                const Icon(Icons.pause_circle_outline_rounded, color: AppColors.warningText, size: 20),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Status Anda sedang Offline. Aktifkan status Online untuk menerima penugasan dari toko KebunKita.',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.warningText,
                      height: 1.35,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _toggleOnline,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.warningText,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    backgroundColor: Colors.white.withValues(alpha: 0.7),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    'Aktifkan',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(15),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildCourierAvatar(
                      name: fullName,
                      size: 46,
                      borderRadius: 10,
                      fontSize: 18,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  fullName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ),
                              if (_isApproved) ...[
                                const SizedBox(width: 6),
                                const Icon(
                                  Icons.verified_rounded,
                                  size: 16,
                                  color: AppColors.primary,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: _isApproved
                                      ? AppColors.primarySoft
                                      : _isRejected
                                          ? const Color(0xFFFEF2F2)
                                          : AppColors.warningBg,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  _isApproved
                                      ? 'Kurir Terverifikasi'
                                      : _isRejected
                                          ? 'Ditolak'
                                          : 'Menunggu Verifikasi',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: _isApproved
                                        ? AppColors.primary
                                        : _isRejected
                                            ? AppColors.danger
                                            : AppColors.warningText,
                                  ),
                                ),
                              ),
                              Text(
                                '$vehicle ($plate)',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: AppColors.divider),
              Container(
                decoration: const BoxDecoration(
                  color: AppColors.surfaceHeader,
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(8)),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                child: Row(
                  children: [
                    Expanded(
                      child: _metricCell(
                        label: 'Total Ongkir',
                        value: AppTheme.formatRupiah(_stats['total_earnings'] ?? 0),
                        highlight: true,
                      ),
                    ),
                    Container(width: 1, height: 30, color: AppColors.border),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 14),
                        child: _metricCell(
                          label: 'Berjalan',
                          value: '${ongoingOrders.length} Tugas',
                        ),
                      ),
                    ),
                    Container(width: 1, height: 30, color: AppColors.border),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 14),
                        child: _metricCell(
                          label: 'Selesai',
                          value: '${_stats['completed_count'] ?? 0} Paket',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        if (ongoingOrders.isNotEmpty) ...[
          const SizedBox(height: 14),
          InkWell(
            onTap: () => _openDetail(ongoingOrders.first),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.primarySoft,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.primaryBorder),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Icon(Icons.two_wheeler_rounded, color: Colors.white, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ongoingOrders.first['status'] == 'picking_up'
                              ? 'Menuju Kebun Penjemputan'
                              : 'Dalam Perjalanan ke Pembeli',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${ongoingOrders.first['tracking_code']} • ${ongoingOrders.first['customer_name'] ?? 'Pembeli'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: const Text(
                      'Lanjutkan',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],

        const SizedBox(height: 16),

        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Tugas Pengantaran',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Pantau penjemputan tanaman & bukti serah terima',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () => setState(() => _tabIndex = 1),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Lihat Semua',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  SizedBox(width: 2),
                  Icon(Icons.chevron_right_rounded, size: 17),
                ],
              ),
            ),
          ],
        ),

        const SizedBox(height: 10),

        TextField(
          onChanged: (v) => setState(() => _searchQuery = v.trim()),
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: 'Cari No. Resi, invoice, nama kebun, atau pembeli...',
            hintStyle: const TextStyle(fontSize: 12.5, color: AppColors.textMuted),
            prefixIcon: const Icon(Icons.search_rounded, color: AppColors.textMuted, size: 19),
            filled: true,
            fillColor: AppColors.surface,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: AppColors.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: AppColors.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: AppColors.primary, width: 1.3),
            ),
          ),
        ),

        const SizedBox(height: 14),

        if (filteredRecent.isEmpty)
          _emptyBox(
            _isApproved
                ? 'Belum ada tugas pengantaran masuk.\nOrder akan muncul otomatis saat penjual menugaskan pengiriman kepada Anda.'
                : 'Tugas pengantaran akan muncul setelah akun Anda diverifikasi oleh Admin KebunKita.',
          )
        else
          ...filteredRecent.take(6).map(_buildWebStyleOrderCard),
      ],
    );
  }

  Widget _metricCell({
    required String label,
    required String value,
    bool highlight = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: highlight ? AppColors.primary : AppColors.textPrimary,
          ),
        ),
      ],
    );
  }

  Widget _buildOrdersTab() {
    final list = _allCombinedOrders.where((o) {
      final st = o['status']?.toString() ?? 'pending';
      if (_orderFilter == 'pending') return st == 'pending';
      if (_orderFilter == 'ongoing') return st == 'picking_up' || st == 'delivering';
      if (_orderFilter == 'completed') return st == 'completed';
      return true;
    }).toList();

    final tabs = [
      {'id': 'all', 'label': 'Semua (${_allCombinedOrders.length})'},
      {'id': 'pending', 'label': 'Order Baru'},
      {'id': 'ongoing', 'label': 'Berjalan'},
      {'id': 'completed', 'label': 'Selesai'},
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(14, 14, 14, 10),
                child: Text(
                  'Daftar Pengantaran',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: tabs.map((t) {
                    final isSelected = _orderFilter == t['id'];
                    return InkWell(
                      onTap: () => setState(() => _orderFilter = t['id']!),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: isSelected ? AppColors.primary : Colors.transparent,
                              width: 2.2,
                            ),
                          ),
                        ),
                        child: Text(
                          t['label']!,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                            color: isSelected ? AppColors.primary : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (list.isEmpty)
          _emptyBox('Tidak ada pengantaran pada tab status ini.')
        else
          ...list.map(_buildWebStyleOrderCard),
      ],
    );
  }

  Widget _buildWalletTab() {
    final completedList = _myOrders.where((o) => o['status'] == 'completed').toList();
    final completedCount = (_stats['completed_count'] as num?)?.toInt() ?? completedList.length;

    double ongkirIncome = (_stats['total_earnings'] as num?)?.toDouble() ?? 0;
    if (ongkirIncome == 0 && completedList.isNotEmpty) {
      for (final o in completedList) {
        ongkirIncome += (num.tryParse('${o['shipping_fee'] ?? 0}') ?? 0).toDouble();
      }
    }

    double extraIncome = 0;
    for (final n in _manualIncomeNotes) {
      extraIncome += (num.tryParse('${n['amount'] ?? 0}') ?? 0).toDouble();
    }

    final totalIncome = ongkirIncome + extraIncome;
    final avgOngkir = completedCount > 0 ? (ongkirIncome / completedCount) : 0;

    final combinedIncomes = <OrderMap>[
      ..._manualIncomeNotes.map((n) => {
            ...n,
            'source': 'manual',
          }),
      ...completedList.map((o) => {
            'id': 'order-${o['id']}',
            'source': 'delivery',
            'category': 'Ongkir Pengantaran',
            'title': '${o['tracking_code'] ?? 'Order'} • ${o['customer_name'] ?? 'Pembeli'}',
            'subtitle': o['dropoff_address']?.toString() ?? '',
            'amount': num.tryParse('${o['shipping_fee'] ?? 0}') ?? 0,
            'created_at': (o['completed_at'] ?? o['updated_at'] ?? o['created_at'] ?? '').toString(),
          }),
    ];

    final filteredIncomes = combinedIncomes.where((item) {
      if (_incomeSourceFilter == 'delivery') return item['source'] == 'delivery';
      if (_incomeSourceFilter == 'manual') return item['source'] == 'manual';
      return true;
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: const BoxDecoration(
                  color: AppColors.surfaceHeader,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
                  border: Border(bottom: BorderSide(color: AppColors.divider)),
                ),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Ringkasan Pendapatan',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.primarySoft,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: AppColors.primaryBorder),
                      ),
                      child: Text(
                        '$completedCount Paket Selesai',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Total Pemasukan Terkumpul',
                      style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      AppTheme.formatRupiah(totalIncome),
                      style: const TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w800,
                        color: AppColors.primary,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: AppColors.divider),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: const BoxDecoration(
                  color: AppColors.surfaceHeader,
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(10)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _metricCell(
                        label: 'Ongkir Sistem',
                        value: AppTheme.formatRupiah(ongkirIncome),
                      ),
                    ),
                    Container(width: 1, height: 28, color: AppColors.border),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: _metricCell(
                          label: 'Tip & Bonus',
                          value: AppTheme.formatRupiah(extraIncome),
                        ),
                      ),
                    ),
                    Container(width: 1, height: 28, color: AppColors.border),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: _metricCell(
                          label: 'Rata-rata',
                          value: AppTheme.formatRupiah(avgOngkir),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 14),

        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 13, 14, 10),
                child: Row(
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Catatan Pemasukan',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Riwayat ongkir order selesai & pemasukan tambahan',
                            style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                          ),
                        ],
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: _showAddIncomeNoteSheet,
                      icon: const Icon(Icons.add_rounded, size: 17),
                      label: const Text('Catat'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(7),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: AppColors.divider),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(
                  children: [
                    _incomeFilterChip('all', 'Semua (${combinedIncomes.length})'),
                    const SizedBox(width: 6),
                    _incomeFilterChip('delivery', 'Ongkir Order'),
                    const SizedBox(width: 6),
                    _incomeFilterChip('manual', 'Tip & Bonus'),
                  ],
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 12),

        if (filteredIncomes.isEmpty)
          _emptyBox(
            'Belum ada catatan pemasukan.\nPemasukan ongkir otomatis masuk saat pengantaran selesai, atau tekan "Catat" untuk menambah tip/bonus.',
          )
        else
          ...filteredIncomes.map((item) {
            final isManual = item['source'] == 'manual';
            final amount = num.tryParse('${item['amount'] ?? 0}') ?? 0;
            final category = item['category']?.toString() ?? 'Pemasukan';
            final title = item['title']?.toString() ?? category;
            final subtitle = item['subtitle']?.toString() ?? '';
            final dateLabel = _formatShortDate(item['created_at']?.toString());

            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: AppColors.border),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: AppColors.primarySoft,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.primaryBorder),
                    ),
                    child: Icon(
                      isManual ? Icons.volunteer_activism_outlined : Icons.payments_outlined,
                      size: 18,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.surfaceHeader,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                category,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                dateLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  color: AppColors.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '+ ${AppTheme.formatRupiah(amount)}',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary,
                        ),
                      ),
                      if (isManual) ...[
                        const SizedBox(height: 6),
                        InkWell(
                          onTap: () async {
                            setState(() {
                              _manualIncomeNotes.removeWhere((e) => e['id'] == item['id']);
                            });
                            await _saveManualIncomeNotes();
                          },
                          child: const Padding(
                            padding: EdgeInsets.all(2),
                            child: Icon(
                              Icons.delete_outline_rounded,
                              size: 16,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            );
          }),
      ],
    );
  }

  Widget _incomeFilterChip(String id, String label) {
    final selected = _incomeSourceFilter == id;
    return InkWell(
      onTap: () => setState(() => _incomeSourceFilter = id),
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? AppColors.primarySoft : AppColors.surfaceHeader,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? AppColors.primary : AppColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? AppColors.primary : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildProfileTab() {
    final fullName = _user['name']?.toString() ?? 'Mitra Kurir';
    final phone = _user['phone']?.toString() ?? '-';
    final email = _user['email']?.toString() ?? '-';
    final vehicle = _user['vehicle_type']?.toString() ?? 'Motor Box Tanaman';
    final plate = _user['plate_number']?.toString() ?? '-';
    final isOnline = _isApproved && (_user['is_online'] == true || _user['is_online'] == 1);
    final hasPhoto = _resolvedPhotoUrl.isNotEmpty;

    final statusLabel = _isApproved
        ? 'Mitra Kurir Terverifikasi'
        : _isRejected
            ? 'Pengajuan Ditolak'
            : 'Menunggu Verifikasi';

    final statusBg = _isApproved
        ? AppColors.primarySoft
        : _isRejected
            ? const Color(0xFFFEF2F2)
            : AppColors.warningBg;

    final statusColor = _isApproved
        ? AppColors.primary
        : _isRejected
            ? AppColors.danger
            : AppColors.warningText;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 22, 16, 18),
                child: Column(
                  children: [
                    GestureDetector(
                      onTap: hasPhoto ? () => _showFullPhotoDialog(fullName) : null,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: AppColors.primary.withValues(alpha: 0.35),
                                width: 2,
                              ),
                            ),
                            child: _buildCourierAvatar(
                              name: fullName,
                              size: 84,
                              borderRadius: 42,
                              fontSize: 30,
                            ),
                          ),
                          if (_isApproved)
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: Container(
                                width: 26,
                                height: 26,
                                decoration: BoxDecoration(
                                  color: AppColors.primary,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: AppColors.surface, width: 2),
                                ),
                                child: const Icon(
                                  Icons.check_rounded,
                                  color: Colors.white,
                                  size: 15,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (hasPhoto) ...[
                      const SizedBox(height: 6),
                      GestureDetector(
                        onTap: () => _showFullPhotoDialog(fullName),
                        child: const Text(
                          'Ketuk foto untuk memperbesar',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.primary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Text(
                      fullName,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      email,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                      decoration: BoxDecoration(
                        color: statusBg,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: _isApproved
                              ? AppColors.primaryBorder
                              : _isRejected
                                  ? const Color(0xFFFECACA)
                                  : AppColors.warningBorder,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _isApproved
                                ? Icons.verified_rounded
                                : _isRejected
                                    ? Icons.cancel_rounded
                                    : Icons.schedule_rounded,
                            size: 14,
                            color: statusColor,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            statusLabel,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: statusColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: AppColors.divider),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 13),
                decoration: const BoxDecoration(
                  color: AppColors.surfaceHeader,
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(12)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _profileStatItem(
                        value: '${_stats['completed_count'] ?? 0}',
                        label: 'Paket Selesai',
                      ),
                    ),
                    Container(width: 1, height: 28, color: AppColors.border),
                    Expanded(
                      child: _profileStatItem(
                        value: AppTheme.formatRupiah(_stats['total_earnings'] ?? 0),
                        label: 'Total Ongkir',
                        valueColor: AppColors.primary,
                      ),
                    ),
                    Container(width: 1, height: 28, color: AppColors.border),
                    Expanded(
                      child: _profileStatItem(
                        value: isOnline ? 'Online' : 'Offline',
                        label: 'Status Kerja',
                        valueColor: isOnline ? AppColors.primary : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 14),

        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Text(
                  'Data Pribadi & Kontak',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              _profileInfoTile(
                icon: Icons.person_outline_rounded,
                label: 'Nama Lengkap',
                value: fullName,
              ),
              const Divider(height: 1, indent: 50, color: AppColors.divider),
              _profileInfoTile(
                icon: Icons.mail_outline_rounded,
                label: 'Alamat Email',
                value: email,
              ),
              const Divider(height: 1, indent: 50, color: AppColors.divider),
              _profileInfoTile(
                icon: Icons.phone_outlined,
                label: 'Nomor Telepon / WhatsApp',
                value: phone,
              ),
            ],
          ),
        ),

        const SizedBox(height: 14),

        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Text(
                  'Informasi Armada',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              _profileInfoTile(
                icon: Icons.two_wheeler_rounded,
                label: 'Jenis Kendaraan',
                value: vehicle,
              ),
              const Divider(height: 1, indent: 50, color: AppColors.divider),
              _profileInfoTile(
                icon: Icons.pin_outlined,
                label: 'Nomor Polisi / Plat',
                value: plate,
              ),
              const Divider(height: 1, indent: 50, color: AppColors.divider),
              _profileInfoTile(
                icon: Icons.verified_user_outlined,
                label: 'Status Akun',
                value: _isApproved
                    ? 'Aktif • Mitra Resmi KebunKita'
                    : _isRejected
                        ? 'Ditolak Admin'
                        : 'Menunggu Verifikasi Admin',
                valueColor: _isApproved ? AppColors.primary : null,
              ),
            ],
          ),
        ),

        const SizedBox(height: 18),

        SizedBox(
          width: double.infinity,
          height: 44,
          child: OutlinedButton.icon(
            onPressed: _confirmLogout,
            icon: const Icon(Icons.logout_rounded, size: 18),
            label: const Text('Keluar dari Akun'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.danger,
              side: const BorderSide(color: AppColors.danger),
              backgroundColor: AppColors.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _profileStatItem({
    required String value,
    required String label,
    Color? valueColor,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: valueColor ?? AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _profileInfoTile({
    required IconData icon,
    required String label,
    required String value,
    Color? valueColor,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: AppColors.surfaceHeader,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.divider),
            ),
            child: Icon(icon, size: 17, color: AppColors.textSecondary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: valueColor ?? AppColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWebStyleOrderCard(OrderMap o) {
    final code = o['tracking_code']?.toString() ?? 'KRM-ORDER';
    final externalInv = _formatInvoiceLabel(o['external_order_id']);
    final shopName = o['shop_name']?.toString() ?? 'Kebun Mitra';
    final customerName = o['customer_name']?.toString() ?? 'Pembeli';
    final pickup = o['pickup_address']?.toString() ?? '-';
    final dropoff = o['dropoff_address']?.toString() ?? '-';
    final items = o['plant_items']?.toString() ?? o['items_summary']?.toString() ?? '';
    final status = o['status']?.toString() ?? 'pending';
    final isCod = o['payment_method']?.toString() == 'cod';
    final fee = AppTheme.formatRupiah(o['shipping_fee'] ?? 0);

    Color badgeBg = AppColors.warningBg;
    Color badgeText = AppColors.warningText;
    Color badgeBorder = AppColors.warningBorder;
    String statusLabel = 'Order Baru';

    if (status == 'picking_up') {
      badgeBg = AppColors.infoBg;
      badgeText = AppColors.infoText;
      badgeBorder = AppColors.infoBorder;
      statusLabel = 'Menuju Kebun';
    } else if (status == 'delivering') {
      badgeBg = AppColors.infoBg;
      badgeText = AppColors.infoText;
      badgeBorder = AppColors.infoBorder;
      statusLabel = 'Dikirim';
    } else if (status == 'completed') {
      badgeBg = AppColors.primarySoft;
      badgeText = AppColors.primary;
      badgeBorder = AppColors.primaryBorder;
      statusLabel = 'Selesai';
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: const BoxDecoration(
              color: AppColors.surfaceHeader,
              borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
              border: Border(bottom: BorderSide(color: AppColors.divider)),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 14,
                  backgroundColor: AppColors.primarySoft,
                  child: Text(
                    customerName.isNotEmpty ? customerName[0].toUpperCase() : 'P',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.primary,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        customerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        externalInv.isNotEmpty ? '$externalInv • $code' : code,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: badgeBorder),
                  ),
                  child: Text(
                    statusLabel,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: badgeText,
                    ),
                  ),
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (items.isNotEmpty) ...[
                  Text(
                    items,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceHeader,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.divider),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            margin: const EdgeInsets.only(top: 3),
                            width: 9,
                            height: 9,
                            decoration: const BoxDecoration(
                              color: AppColors.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Jemput • $shopName',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.primary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  pickup,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Padding(
                        padding: const EdgeInsets.only(left: 4, top: 4, bottom: 4),
                        child: Container(
                          width: 1.5,
                          height: 14,
                          color: AppColors.border,
                        ),
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.location_on_rounded,
                              size: 13,
                              color: AppColors.danger,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Tujuan Pengantaran',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  dropoff,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 9),
                        child: Divider(height: 1, color: AppColors.divider),
                      ),
                      Row(
                        children: [
                          const Icon(
                            Icons.payments_outlined,
                            size: 14,
                            color: AppColors.textMuted,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            isCod ? 'Tunai (COD)' : 'Lunas (Non-Tunai)',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: AppColors.divider)),
            ),
            child: Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Ongkos Kirim',
                      style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      fee,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                ElevatedButton(
                  onPressed: () => _openDetail(o),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: Text(
                    status == 'completed' ? 'Lihat Rincian' : 'Proses Pengantaran',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyBox(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 34),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppColors.surfaceHeader,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(
              Icons.inbox_outlined,
              size: 22,
              color: AppColors.textMuted,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12.5,
              color: AppColors.textMuted,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}