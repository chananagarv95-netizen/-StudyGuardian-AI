import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'scan_qr_screen.dart';
import '../../core/di/providers.dart';
import 'package:shared/utils/logger.dart';
import 'package:uuid/uuid.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

class JoinFamilyScreen extends ConsumerStatefulWidget {
  const JoinFamilyScreen({super.key});

  @override
  ConsumerState<JoinFamilyScreen> createState() => _JoinFamilyScreenState();
}

class _JoinFamilyScreenState extends ConsumerState<JoinFamilyScreen> {
  final _codeController = TextEditingController();
  bool _isLoading = false;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final code = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScanQRScreen()),
    );
    if (code == null || !mounted) return;
    _codeController.text = code.trim().toUpperCase();
    await _joinFamily();
  }

  Future<void> _joinFamily() async {
    final code = _codeController.text.trim().toUpperCase();
    if (code.length != 6) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The family code has 6 characters')),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final user = ref.read(authStateProvider).valueOrNull;
      if (user == null) throw Exception('Not signed in');

      final familyId = await ref
          .read(firestoreServiceProvider)
          .joinFamilyByCode(code, user.uid);
      if (familyId == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text(
                    'No family uses that code. Check it on the parent app.')),
          );
        }
        return;
      }

      final hive = ref.read(hiveServiceProvider);
      final pendingFamily = hive.getSettings(kPendingFamilyIdKey) as String?;
      final pendingId = pendingFamily == familyId
          ? hive.getSettings(kPendingDeviceIdKey) as String?
          : null;
      final deviceId = pendingId ?? const Uuid().v4();
      await hive.saveSettings(kPendingFamilyIdKey, familyId);
      await hive.saveSettings(kPendingDeviceIdKey, deviceId);
      var registeredId = deviceId;
      try {
        final device = await ref
            .read(deviceRepositoryProvider)
            .registerDevice(user.uid, familyId, deviceId: deviceId);
        registeredId = device.id;
      } on FirebaseException catch (e) {
        if (e.code != 'permission-denied') rethrow;
        // Existing pending IDs reject an overwrite under the device rules.
        final existing =
            await ref.read(firestoreServiceProvider).getDevice(deviceId);
        if (existing == null ||
            existing.userId != user.uid ||
            existing.familyId != familyId ||
            existing.unpaired) rethrow;
      }

      // Persist the pairing; this was never saved before, so nothing synced.
      await hive.saveSettings(kFamilyIdKey, familyId);
      await hive.saveSettings(kDeviceIdKey, registeredId);
      await hive.saveSettings(kPendingDeviceIdKey, null);
      await hive.saveSettings(kPendingFamilyIdKey, null);
      // The router moves on to permissions / home when this changes.
      ref.read(pairedDeviceIdProvider.notifier).state = registeredId;
    } catch (e, st) {
      AppLogger.e('JoinFamily', 'Failed to join family', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Could not join the family. Check your connection and try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Join Family')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 24),
            const Icon(Icons.family_restroom,
                size: 64, color: Color(0xFF6366F1)),
            const SizedBox(height: 24),
            const Text(
              'Enter the family code provided on your parent\'s device.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16),
            ),
            const SizedBox(height: 32),
            TextField(
              controller: _codeController,
              decoration: const InputDecoration(
                labelText: 'Family Code',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.qr_code),
              ),
              textCapitalization: TextCapitalization.characters,
              maxLength: 6,
              onSubmitted: (_) => _joinFamily(),
            ),
            const SizedBox(height: 24),
            if (_isLoading)
              const Center(child: CircularProgressIndicator())
            else
              ElevatedButton(
                onPressed: _joinFamily,
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  backgroundColor: const Color(0xFF6366F1),
                  foregroundColor: Colors.white,
                ),
                child: const Text('Join Family'),
              ),
            if (!_isLoading) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _scan,
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan QR code'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
