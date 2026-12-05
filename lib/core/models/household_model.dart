import 'package:gps_cielo/core/utils/prayer_day.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:gps_cielo/core/data/geo_record.dart';

class HouseholdModel {
  final String id;
  final int number;

  /// The name the user gave this household (private to them, stored in
  /// their `household_status/{id}`), or null when none was set.
  final String? residentName;

  /// The recorded property owner from Melissa Property (public record),
  /// known after an address check of this home. Not necessarily who lives
  /// there. Never stored in the user's status document.
  final String? ownerName;

  /// A second recorded owner (public record), shown in the details only.
  final String? ownerSecondName;

  /// True when the recorded owner is a company or trust (public record).
  final bool ownerIsEntity;

  /// Melissa property use, e.g. "Single Family Residential" (null when not
  /// known).
  final String? propertyClass;
  final String address;
  final String cityStateZip;
  final bool isPrayed;
  final bool isVisited;
  final bool isInvited;
  final bool hasFollowUp;
  final String? followUpDate;
  final String? lastUpdated;
  final String? notes;
  final double latitude;
  final double longitude;
  final DateTime? prayedAt;
  final DateTime? updatedAt;

  HouseholdModel({
    required this.id,
    required this.number,
    String? residentName,
    String? ownerName,
    String? ownerSecondName,
    this.ownerIsEntity = false,
    this.propertyClass,
    required this.address,
    this.cityStateZip = '',
    this.isPrayed = false,
    this.isVisited = false,
    this.isInvited = false,
    this.hasFollowUp = false,
    this.followUpDate,
    this.lastUpdated,
    this.notes,
    this.latitude = 0,
    this.longitude = 0,
    this.prayedAt,
    this.updatedAt,
  }) : residentName = cleanName(residentName),
       ownerName = cleanName(ownerName),
       ownerSecondName = cleanName(ownerSecondName);

  /// Longest resident name stored (Firestore rules allow 120).
  static const int maxNameLength = 120;

  /// The title when a household has no resident name and no recorded
  /// owner (the street address is always shown under the title).
  static const String unnamed = 'Unknown Resident';

  static final RegExp _placeholder = RegExp(
    r'^(resident|neighbor|demo household \d{3})$',
    caseSensitive: false,
  );

  /// A name as stored: trimmed and at most [maxNameLength] characters, or
  /// null when empty or a placeholder ("Resident", "Neighbor", "Demo
  /// Household NNN" — written by older versions, not by the user).
  static String? cleanName(Object? raw) {
    final name = raw?.toString().trim() ?? '';
    if (name.isEmpty || _placeholder.hasMatch(name)) return null;
    return name.length > maxNameLength
        ? name.substring(0, maxNameLength).trim()
        : name;
  }

  /// The title shown for the household, everywhere (never empty):
  ///   1. the resident name the user gave it (private to them),
  ///   2. the recorded property owner (Melissa, from the shared cache),
  ///   3. "Unknown Resident".
  /// The street address is always shown under it.
  String get displayName => residentName ?? ownerName ?? unnamed;

  /// True when the title is the recorded owner (label it as such).
  bool get showsOwnerName => residentName == null && ownerName != null;

  /// How a recorded owner is labelled everywhere. Never "resident": the
  /// owner may not live there.
  static const String ownerLabel = 'Property Owner (Public Record)';

  /// A copy with [name] as the resident name (null or empty removes it).
  HouseholdModel withName(String? name) {
    return HouseholdModel(
      id: id,
      number: number,
      residentName: name,
      ownerName: ownerName,
      ownerSecondName: ownerSecondName,
      ownerIsEntity: ownerIsEntity,
      propertyClass: propertyClass,
      address: address,
      cityStateZip: cityStateZip,
      isPrayed: isPrayed,
      isVisited: isVisited,
      isInvited: isInvited,
      hasFollowUp: hasFollowUp,
      followUpDate: followUpDate,
      lastUpdated: lastUpdated,
      notes: notes,
      latitude: latitude,
      longitude: longitude,
      prayedAt: prayedAt,
      updatedAt: updatedAt,
    );
  }

  String get fullAddress =>
      cityStateZip.isEmpty ? address : '$address, $cityStateZip';

  /// Whether [status] counts as prayed for in the cycle that started at
  /// [cycleStart] (null = every prayer counts).
  static bool prayedInCycle(
    Map<String, dynamic>? status,
    DateTime? cycleStart,
  ) {
    if (status?['isPrayed'] != true) return false;
    if (cycleStart == null) return true;
    final prayedAt = _toDate(status?['prayedAt']);
    return prayedAt != null && !prayedAt.isBefore(cycleStart);
  }

  /// True when prayed for in the same prayer day as [now] (the day the
  /// server counts the daily limit in: see [PrayerDay]).
  bool prayedOn(DateTime now) {
    final at = prayedAt;
    return isPrayed && at != null && PrayerDay.same(at, now);
  }

  /// True when any status is set (shown on the Follow-up screen).
  bool get hasActivity =>
      isPrayed ||
      isVisited ||
      isInvited ||
      hasFollowUp ||
      (notes?.trim().isNotEmpty ?? false);

  /// A household known only from the user's status document (it may be
  /// outside the area currently loaded). The status stores name and address.
  factory HouseholdModel.fromStatus({
    required String id,
    required Map<String, dynamic> status,
    required int number,
    DateTime? cycleStart,
  }) {
    final updatedAt = _toDate(status['updatedAt']);
    return HouseholdModel(
      id: id,
      number: number,
      residentName: status['residentName']?.toString(),
      address: status['address']?.toString() ?? '',
      isPrayed: prayedInCycle(status, cycleStart),
      isVisited: status['isVisited'] == true,
      isInvited: status['isInvited'] == true,
      hasFollowUp: status['hasFollowUp'] == true,
      followUpDate: status['followUpDate']?.toString(),
      notes: status['notes']?.toString(),
      prayedAt: _toDate(status['prayedAt']),
      updatedAt: updatedAt,
      lastUpdated: _describeUpdatedAt(updatedAt),
    );
  }

  /// Builds a household from the shared `households/{id}` document merged with
  /// the signed-in user's `household_status/{id}` document (if any).
  factory HouseholdModel.fromFirestore({
    required DocumentSnapshot<Map<String, dynamic>> doc,
    Map<String, dynamic>? status,
    required int number,
    DateTime? cycleStart,
  }) {
    final data = doc.data() ?? const <String, dynamic>{};
    final geo = data['geo'];
    final geopoint = geo is Map ? geo['geopoint'] : null;
    final updatedAt = _toDate(status?['updatedAt']);

    return HouseholdModel(
      id: doc.id,
      number: number,
      residentName: status?['residentName']?.toString(),
      address: data['address']?.toString() ?? '',
      cityStateZip: data['cityStateZip']?.toString() ?? '',
      latitude: geopoint is GeoPoint ? geopoint.latitude : 0,
      longitude: geopoint is GeoPoint ? geopoint.longitude : 0,
      isPrayed: prayedInCycle(status, cycleStart),
      isVisited: status?['isVisited'] == true,
      isInvited: status?['isInvited'] == true,
      hasFollowUp: status?['hasFollowUp'] == true,
      followUpDate: status?['followUpDate']?.toString(),
      notes: status?['notes']?.toString(),
      prayedAt: _toDate(status?['prayedAt']),
      updatedAt: updatedAt,
      lastUpdated: _describeUpdatedAt(updatedAt),
    );
  }

  /// Builds a household from a [GeoRecord] (a `households` document or an
  /// Overture cell entry) merged with the signed-in user's status document.
  factory HouseholdModel.fromRecord({
    required GeoRecord record,
    Map<String, dynamic>? status,
    required int number,
    DateTime? cycleStart,
  }) {
    final updatedAt = _toDate(status?['updatedAt']);
    return HouseholdModel(
      id: record.id,
      number: number,
      residentName: status?['residentName']?.toString(),
      ownerName: record.ownerName,
      ownerSecondName: record.ownerSecondName,
      ownerIsEntity: record.ownerIsEntity,
      propertyClass: record.propertyClass,
      address: record.address,
      cityStateZip: record.cityStateZip,
      latitude: record.latitude,
      longitude: record.longitude,
      isPrayed: prayedInCycle(status, cycleStart),
      isVisited: status?['isVisited'] == true,
      isInvited: status?['isInvited'] == true,
      hasFollowUp: status?['hasFollowUp'] == true,
      followUpDate: status?['followUpDate']?.toString(),
      notes: status?['notes']?.toString(),
      prayedAt: _toDate(status?['prayedAt']),
      updatedAt: updatedAt,
      lastUpdated: _describeUpdatedAt(updatedAt),
    );
  }

  factory HouseholdModel.fromJson(Map<String, dynamic> json) {
    return HouseholdModel(
      id: json['id']?.toString() ?? '',
      number: json['number'] is int
          ? json['number']
          : int.tryParse(json['number']?.toString() ?? '1') ?? 1,
      residentName: json['residentName']?.toString(),
      address: json['address']?.toString() ?? '',
      cityStateZip: json['cityStateZip']?.toString() ?? '',
      isPrayed: json['isPrayed'] == true,
      isVisited: json['isVisited'] == true,
      isInvited: json['isInvited'] == true,
      hasFollowUp: json['hasFollowUp'] == true,
      followUpDate: json['followUpDate']?.toString(),
      lastUpdated: json['lastUpdated']?.toString(),
      notes: json['notes']?.toString(),
      latitude: (json['latitude'] as num?)?.toDouble() ?? 0,
      longitude: (json['longitude'] as num?)?.toDouble() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'number': number,
      'residentName': residentName,
      'address': address,
      'cityStateZip': cityStateZip,
      'isPrayed': isPrayed,
      'isVisited': isVisited,
      'isInvited': isInvited,
      'hasFollowUp': hasFollowUp,
      'followUpDate': followUpDate,
      'lastUpdated': lastUpdated,
      'notes': notes,
      'latitude': latitude,
      'longitude': longitude,
    };
  }

  /// The per-user fields written to `users/{uid}/household_status/{id}`.
  /// `residentName` is not included: it is written only when the user
  /// changes it (see `HouseholdRepository.saveStatus`).
  Map<String, dynamic> toStatusFirestore() {
    return {
      'isPrayed': isPrayed,
      'isVisited': isVisited,
      'isInvited': isInvited,
      'hasFollowUp': hasFollowUp,
      'followUpDate': hasFollowUp ? followUpDate : null,
      'notes': notes,
      'address': fullAddress,
    };
  }

  bool hasSameStatusAs(HouseholdModel other) {
    return isPrayed == other.isPrayed &&
        isVisited == other.isVisited &&
        isInvited == other.isInvited &&
        hasFollowUp == other.hasFollowUp &&
        followUpDate == other.followUpDate &&
        notes == other.notes &&
        residentName == other.residentName;
  }

  HouseholdModel copyWith({
    String? id,
    int? number,
    String? residentName,
    String? ownerName,
    String? ownerSecondName,
    bool? ownerIsEntity,
    String? propertyClass,
    String? address,
    String? cityStateZip,
    bool? isPrayed,
    bool? isVisited,
    bool? isInvited,
    bool? hasFollowUp,
    String? followUpDate,
    String? lastUpdated,
    String? notes,
    double? latitude,
    double? longitude,
    DateTime? prayedAt,
    DateTime? updatedAt,
  }) {
    return HouseholdModel(
      id: id ?? this.id,
      number: number ?? this.number,
      residentName: residentName ?? this.residentName,
      ownerName: ownerName ?? this.ownerName,
      ownerSecondName: ownerSecondName ?? this.ownerSecondName,
      ownerIsEntity: ownerIsEntity ?? this.ownerIsEntity,
      propertyClass: propertyClass ?? this.propertyClass,
      address: address ?? this.address,
      cityStateZip: cityStateZip ?? this.cityStateZip,
      isPrayed: isPrayed ?? this.isPrayed,
      isVisited: isVisited ?? this.isVisited,
      isInvited: isInvited ?? this.isInvited,
      hasFollowUp: hasFollowUp ?? this.hasFollowUp,
      followUpDate: followUpDate ?? this.followUpDate,
      lastUpdated: lastUpdated ?? this.lastUpdated,
      notes: notes ?? this.notes,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      prayedAt: prayedAt ?? this.prayedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  static DateTime? _toDate(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  static String? _describeUpdatedAt(DateTime? updatedAt) {
    if (updatedAt == null) return null;
    final diff = DateTime.now().difference(updatedAt);
    if (diff.inMinutes < 1) return 'Updated just now';
    if (diff.inHours < 1) return 'Updated ${diff.inMinutes} min ago';
    if (diff.inDays < 1) return 'Updated ${diff.inHours} h ago';
    if (diff.inDays == 1) return 'Updated yesterday';
    return 'Updated ${diff.inDays} days ago';
  }
}
