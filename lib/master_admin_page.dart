import 'package:flutter/material.dart';
import 'app_top_notice.dart';
import 'personal_cloud.dart';
import 'main.dart' show CloudConnectPage, fadePage;

class MasterAdminPage extends StatefulWidget {
  const MasterAdminPage({super.key});
  @override
  State<MasterAdminPage> createState() => _MasterAdminPageState();
}

class _MasterAdminPageState extends State<MasterAdminPage> {
  List<ManagedCloudUser> _users = const [];
  CloudAdminSettings _settings = const CloudAdminSettings(
    pricingMonthly: 0, pricingYearly: 0, pricingLifetime: 0, activeCloudUrl: '');
  bool _loading = true;
  String? _error;
  String _filter = 'all';
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        PersonalCloud.instance.adminListUsers(),
        PersonalCloud.instance.adminGetSettings(),
      ]);
      if (mounted) {
        setState(() {
          _users = results[0] as List<ManagedCloudUser>;
          _settings = results[1] as CloudAdminSettings;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Bad state: ', '');
          _loading = false;
        });
      }
    }
  }

  List<CloudPricingPlan> get _availablePlans => _settings.plans.isNotEmpty
      ? _settings.plans
      : [
          CloudPricingPlan(
            id: 'monthly', name: '1 Month', durationDays: 30, price: _settings.pricingMonthly),
          CloudPricingPlan(
            id: 'yearly', name: '1 Year', durationDays: 365, price: _settings.pricingYearly),
          CloudPricingPlan(
            id: 'lifetime', name: 'Lifetime', durationDays: 0, price: _settings.pricingLifetime),
        ];

  String _fmtDateTime(int? ms) {
    if (ms == null || ms == 0) return 'Never';
    final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  void _notice(String message) => FileShareTopNotice.show(context, message);

  Future<void> _openPricingPlansDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          final plans = _availablePlans;
          return AlertDialog(
            title: const Text('Pricing Plans & Durations'),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Create custom durations (e.g. 1 Month, 3 Months, 1 Year, Lifetime) '
                      'and set prices in ₹. These auto-fill when approving or editing clients.',
                      style: TextStyle(fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    for (final p in plans)
                      Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          dense: true,
                          title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Text('${p.durationLabel}  •  ₹${p.price}'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Edit plan',
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                onPressed: () async {
                                  await _openEditPlanDialog(existing: p);
                                  setDialog(() {});
                                },
                              ),
                              IconButton(
                                tooltip: 'Delete plan',
                                icon: const Icon(Icons.delete_outline, size: 18, color: Colors.redAccent),
                                onPressed: () async {
                                  try {
                                    final updated = await PersonalCloud.instance.adminDeletePlan(p.id);
                                    if (mounted) {
                                      setState(() => _settings = updated);
                                      setDialog(() {});
                                    }
                                  } catch (e) {
                                    if (mounted) _notice('Failed: $e');
                                  }
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton.icon(
                onPressed: () async {
                  await _openEditPlanDialog();
                  setDialog(() {});
                },
                icon: const Icon(Icons.add),
                label: const Text('Add Custom Plan'),
              ),
              FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openEditPlanDialog({CloudPricingPlan? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final daysCtrl = TextEditingController(text: (existing?.durationDays ?? 90).toString());
    final priceCtrl = TextEditingController(text: (existing?.price ?? 0).toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Add Custom Plan' : 'Edit Plan'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Plan Name (e.g. 3 Months Pro)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: daysCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Duration in Days (0 = Lifetime)',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: priceCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Price (₹)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final updated = await PersonalCloud.instance.adminSavePlan(
        id: existing?.id,
        name: nameCtrl.text.trim().isEmpty ? 'Custom Plan' : nameCtrl.text.trim(),
        durationDays: int.tryParse(daysCtrl.text.trim()) ?? 30,
        price: int.tryParse(priceCtrl.text.trim()) ?? 0,
      );
      if (mounted) {
        setState(() => _settings = updated);
        _notice('Pricing plan saved.');
      }
    } catch (e) {
      if (mounted) _notice('Save failed: $e');
    }
  }

  Future<void> _openCloudServerDialog() async {
    final urlCtrl = TextEditingController(
      text: _settings.activeCloudUrl.isNotEmpty
          ? _settings.activeCloudUrl
          : (PersonalCloud.instance.workerOrigin ?? PersonalCloud.defaultCentralCloudUrl),
    );
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cloudflare Server Switcher'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Switch the active Cloudflare Worker URL for all clients, or provision '
              'a new Cloudflare account with 1-Click Connect.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: urlCtrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Active Worker URL',
                hintText: 'https://name.account.workers.dev',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'provision'),
            child: const Text('1-Click Provision New'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Save & Sync'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'provision') {
      await Navigator.of(context).push(
        fadePage(CloudConnectPage(mode: ThemeMode.system, onMode: (_) {})),
      );
      await _load();
      return;
    }
    try {
      await PersonalCloud.instance.adminSaveSettings(activeCloudUrl: urlCtrl.text.trim());
      if (mounted) {
        _notice('Active Cloudflare server updated for all clients.');
        await _load();
      }
    } catch (e) {
      if (mounted) _notice('Update failed: $e');
    }
  }

  Future<void> _openResetPasswordDialog(ManagedCloudUser user) async {
    final passCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Reset Password: ${user.email}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Last Reset: ${_fmtDateTime(user.lastPasswordResetAt)}',
              style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 10),
            TextField(
              controller: passCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'New Password (6+ chars)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Update Password')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (passCtrl.text.length < 6) {
      _notice('Password must be at least 6 characters.');
      return;
    }
    try {
      await PersonalCloud.instance.adminUpdateUser(user.id, newPassword: passCtrl.text);
      if (mounted) {
        _notice('Password reset for ${user.email}.');
        await _load();
      }
    } catch (e) {
      if (mounted) _notice('Reset failed: $e');
    }
  }

  Future<void> _openApproveOrEditDialog(ManagedCloudUser user, {required bool approve}) async {
    final plans = _availablePlans;
    CloudPricingPlan? selectedPlan = plans.cast<CloudPricingPlan?>().firstWhere(
      (p) => p!.name == user.licensePlan || p.id == user.licensePlan,
      orElse: () => plans.first,
    );
    String planName = selectedPlan?.name ?? user.licensePlan;
    final nameCtrl = TextEditingController(text: user.name);
    final phoneCtrl = TextEditingController(text: user.phone);
    final daysCtrl = TextEditingController(
      text: (selectedPlan?.durationDays ?? (planName == 'yearly' ? 365 : planName == 'lifetime' ? 0 : 30)).toString(),
    );
    final priceCtrl = TextEditingController(
      text: (approve && user.licensePrice == 0
          ? (selectedPlan?.price ?? 0)
          : user.licensePrice).toString(),
    );
    final quotaCtrl = TextEditingController(
      text: (user.dailyQuotaBytes ~/ (1024 * 1024)).clamp(10, 102400).toString(),
    );
    bool renew = approve;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(approve ? 'Approve Client' : 'Edit Client & License'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(user.email, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Client Name'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Mobile Number'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: plans.any((p) => p.name == planName) ? planName : null,
                  decoration: const InputDecoration(labelText: 'Select Pricing Plan'),
                  items: [
                    for (final p in plans)
                      DropdownMenuItem(
                        value: p.name,
                        child: Text('${p.name} (${p.durationLabel} • ₹${p.price})'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    final match = plans.firstWhere((p) => p.name == v);
                    setDialog(() {
                      planName = match.name;
                      daysCtrl.text = match.durationDays.toString();
                      priceCtrl.text = match.price.toString();
                    });
                  },
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: daysCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Duration Days (0=Life)'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: priceCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Price (₹)'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: quotaCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Daily Quota (MB)'),
                ),
                if (!approve) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: renew,
                    onChanged: (v) => setDialog(() => renew = v ?? false),
                    title: const Text('Renew expiry from today'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(approve ? 'Approve & Activate' : 'Save Changes'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final price = int.tryParse(priceCtrl.text.trim()) ?? 0;
    final days = int.tryParse(daysCtrl.text.trim()) ?? 30;
    final quotaMb = (int.tryParse(quotaCtrl.text.trim()) ?? 200).clamp(1, 102400);
    try {
      if (approve) {
        await PersonalCloud.instance.adminApproveUser(
          user.id,
          licensePlan: planName,
          durationDays: days,
          licensePrice: price,
          dailyQuotaBytes: quotaMb * 1024 * 1024,
        );
        if (nameCtrl.text.trim() != user.name || phoneCtrl.text.trim() != user.phone) {
          await PersonalCloud.instance.adminUpdateUser(
            user.id,
            name: nameCtrl.text.trim(),
            phone: phoneCtrl.text.trim(),
          );
        }
        if (mounted) _notice('Approved ${user.email}');
      } else {
        await PersonalCloud.instance.adminUpdateUser(
          user.id,
          name: nameCtrl.text.trim(),
          phone: phoneCtrl.text.trim(),
          licensePlan: planName,
          durationDays: days,
          licensePrice: price,
          dailyQuotaBytes: quotaMb * 1024 * 1024,
          renewLicense: renew,
        );
        if (mounted) _notice('Updated ${user.email}');
      }
      await _load();
    } catch (e) {
      if (mounted) _notice('Action failed: $e');
    }
  }

  Future<void> _openCreateUserDialog() async {
    final plans = _availablePlans;
    CloudPricingPlan? selected = plans.isNotEmpty ? plans.first : null;
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    String planName = selected?.name ?? '1 Month';
    final daysCtrl = TextEditingController(text: (selected?.durationDays ?? 30).toString());
    final priceCtrl = TextEditingController(text: (selected?.price ?? 0).toString());
    final quotaCtrl = TextEditingController(text: '200');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('Create Client Account'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Client Name')),
                const SizedBox(height: 8),
                TextField(
                  controller: phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Mobile Number'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: passCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Password (6+ chars)'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: plans.any((p) => p.name == planName) ? planName : null,
                  decoration: const InputDecoration(labelText: 'Select Pricing Plan'),
                  items: [
                    for (final p in plans)
                      DropdownMenuItem(
                        value: p.name,
                        child: Text('${p.name} (${p.durationLabel} • ₹${p.price})'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    final match = plans.firstWhere((p) => p.name == v);
                    setDialog(() {
                      planName = match.name;
                      daysCtrl.text = match.durationDays.toString();
                      priceCtrl.text = match.price.toString();
                    });
                  },
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: daysCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Days (0=Life)'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: priceCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Price (₹)'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: quotaCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Daily Quota (MB)'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await PersonalCloud.instance.adminCreateUser(
        email: emailCtrl.text.trim(),
        password: passCtrl.text,
        name: nameCtrl.text.trim(),
        phone: phoneCtrl.text.trim(),
        licensePlan: planName,
        durationDays: int.tryParse(daysCtrl.text.trim()) ?? 30,
        licensePrice: int.tryParse(priceCtrl.text.trim()) ?? 0,
        dailyQuotaBytes: (int.tryParse(quotaCtrl.text.trim()) ?? 200).clamp(1, 102400) * 1024 * 1024,
      );
      if (mounted) _notice('Created ${emailCtrl.text.trim()}');
      await _load();
    } catch (e) {
      if (mounted) _notice('Create failed: $e');
    }
  }

  Future<void> _setStatus(ManagedCloudUser user, String status) async {
    try {
      await PersonalCloud.instance.adminUpdateUser(user.id, status: status);
      if (mounted) _notice('${user.email} is now $status');
      await _load();
    } catch (e) {
      if (mounted) _notice('Status update failed: $e');
    }
  }

  Future<void> _openDeleteUserDialog(ManagedCloudUser user) async {
    final confirmCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          final matches = confirmCtrl.text.trim().toUpperCase() == 'DELETE';
          return AlertDialog(
            title: const Text('Delete Client Account'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'You are about to delete "${user.name.isEmpty ? user.email : user.name}" (${user.email}).',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Type DELETE below to enable permanent deletion:',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: confirmCtrl,
                  autofocus: true,
                  onChanged: (_) => setDialog(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Type DELETE to confirm',
                    hintText: 'DELETE',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
                onPressed: matches ? () => Navigator.pop(ctx, true) : null,
                child: const Text('Delete'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await PersonalCloud.instance.adminDeleteUser(user.id);
      if (mounted) _notice('Deleted ${user.email}');
      await _load();
    } catch (e) {
      if (mounted) _notice('Delete failed: $e');
    }
  }

  String _fmtMb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  String _fmtExpiry(int? ms) {
    if (ms == null) return 'Lifetime';
    final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Widget _statChip(String label, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: color)),
              Text(label, style: const TextStyle(fontSize: 11)),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final clients = _users.where((u) => u.role != 'master_admin').toList();
    final pendingCount = clients.where((u) => u.status == 'pending').length;
    final activeCount = clients.where((u) => u.status == 'active').length;
    final totalDevices = clients.fold<int>(0, (sum, u) => sum + u.devices.length);

    final filtered = clients.where((u) {
      if (_filter != 'all' && u.status != _filter) return false;
      if (_searchQuery.isEmpty) return true;
      final q = _searchQuery.toLowerCase();
      return u.email.toLowerCase().contains(q) ||
          u.name.toLowerCase().contains(q) ||
          u.phone.toLowerCase().contains(q) ||
          u.devices.any((d) =>
              d.deviceName.toLowerCase().contains(q) ||
              d.ipAddress.toLowerCase().contains(q) ||
              d.localIp.toLowerCase().contains(q));
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Master Admin Console'),
        actions: [
          IconButton(tooltip: 'Pricing Plans', onPressed: _openPricingPlansDialog, icon: const Icon(Icons.payments_outlined)),
          IconButton(tooltip: 'Switch Cloudflare Server', onPressed: _openCloudServerDialog, icon: const Icon(Icons.cloud_sync_outlined)),
          IconButton(tooltip: 'Add Client', onPressed: _openCreateUserDialog, icon: const Icon(Icons.person_add_alt_1_outlined)),
          IconButton(tooltip: 'Refresh', onPressed: _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, style: const TextStyle(color: Colors.redAccent)),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: const Text('Retry')),
                    ],
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _statChip('Total Clients', '${clients.length}', Icons.people_outline, Colors.blue),
                          _statChip('Active', '$activeCount', Icons.verified_user_outlined, Colors.green),
                          _statChip('Pending', '$pendingCount', Icons.hourglass_top_rounded, Colors.orange),
                          _statChip('Devices', '$totalDevices', Icons.devices_outlined, Colors.purple),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (v) => setState(() => _searchQuery = v.trim()),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(Icons.search),
                          hintText: 'Search client name, email, mobile, device or IP...',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() => _searchQuery = '');
                                  },
                                )
                              : null,
                        ),
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      child: Row(
                        children: [
                          for (final f in ['all', 'pending', 'active', 'deactivated'])
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(f.toUpperCase()),
                                selected: _filter == f,
                                onSelected: (_) => setState(() => _filter = f),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: filtered.isEmpty
                          ? const Center(child: Text('No matching clients found.'))
                          : ListView.builder(
                              padding: const EdgeInsets.all(12),
                              itemCount: filtered.length,
                              itemBuilder: (context, i) {
                                final u = filtered[i];
                                final statusColor = u.status == 'active'
                                    ? Colors.green
                                    : u.status == 'pending'
                                        ? Colors.orange
                                        : Colors.redAccent;
                                return Card(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    u.name.isEmpty ? u.email : u.name,
                                                    style: const TextStyle(
                                                      fontWeight: FontWeight.w700,
                                                      fontSize: 15,
                                                    ),
                                                  ),
                                                  Text(u.email, style: const TextStyle(fontSize: 12)),
                                                  if (u.phone.isNotEmpty)
                                                    Text('Mobile: ${u.phone}',
                                                      style: const TextStyle(fontSize: 12)),
                                                ],
                                              ),
                                            ),
                                            Chip(
                                              label: Text(u.status.toUpperCase(),
                                                style: const TextStyle(fontSize: 11)),
                                              backgroundColor: statusColor.withValues(alpha: 0.16),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          'Plan: ${u.licensePlan} (₹${u.licensePrice}) • '
                                          'Expires: ${_fmtExpiry(u.licenseExpiresAt)} • '
                                          'Devices: ${u.devices.length}',
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                        Text(
                                          'Today: ${_fmtMb(u.totalUsedBytes)} / ${_fmtMb(u.dailyQuotaBytes)} '
                                          '(QR: ${_fmtMb(u.qrUsedBytes)}, Cloud: ${_fmtMb(u.transferUsedBytes)}) • '
                                          'Last Reset: ${_fmtDateTime(u.lastPasswordResetAt)}',
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                        if (u.devices.isNotEmpty) ...[
                                          const SizedBox(height: 8),
                                          Container(
                                            width: double.infinity,
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .surfaceContainerHighest
                                                  .withValues(alpha: 0.45),
                                              borderRadius: BorderRadius.circular(8),
                                            ),
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                const Text('Connected Devices & Network:',
                                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                                                const SizedBox(height: 4),
                                                for (final d in u.devices)
                                                  Padding(
                                                    padding: const EdgeInsets.only(bottom: 2),
                                                    child: Text(
                                                      '• ${d.deviceName.isEmpty ? d.deviceId : d.deviceName} '
                                                      '(${d.platform.isEmpty ? "Unknown OS" : d.platform}) — '
                                                      '${d.networkType.isEmpty ? "Net" : d.networkType} | '
                                                      'LAN IP: ${d.localIp.isEmpty ? "-" : d.localIp} | '
                                                      'Public IP: ${d.ipAddress.isEmpty ? "-" : d.ipAddress} '
                                                      '(${_fmtDateTime(d.lastSeenAt)})',
                                                      style: const TextStyle(fontSize: 11),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 8),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 6,
                                          children: [
                                            if (u.status == 'pending')
                                              FilledButton.tonal(
                                                onPressed: () => _openApproveOrEditDialog(u, approve: true),
                                                child: const Text('Approve'),
                                              ),
                                            OutlinedButton(
                                              onPressed: () => _openApproveOrEditDialog(u, approve: false),
                                              child: const Text('Edit Plan & Info'),
                                            ),
                                            OutlinedButton(
                                              onPressed: () => _openResetPasswordDialog(u),
                                              child: const Text('Reset Password'),
                                            ),
                                            if (u.status == 'active')
                                              OutlinedButton(
                                                onPressed: () => _setStatus(u, 'deactivated'),
                                                child: const Text('Deactivate'),
                                              )
                                            else if (u.status == 'deactivated')
                                              OutlinedButton(
                                                onPressed: () => _setStatus(u, 'active'),
                                                child: const Text('Reactivate'),
                                              ),
                                            OutlinedButton(
                                              style: OutlinedButton.styleFrom(foregroundColor: Colors.redAccent),
                                              onPressed: () => _openDeleteUserDialog(u),
                                              child: const Text('Delete'),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
    );
  }
}
