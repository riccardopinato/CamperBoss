import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'data_integrity_service.dart';
import 'document_storage_service.dart';
import 'travel_history_service.dart';
import 'user_state_backup_service.dart';
import '../../data/models/app_reminder.dart';
import '../../data/models/checklist_item.dart';
import '../../data/models/finance_models.dart';
import '../../data/models/journal_entry.dart';
import '../../data/models/maintenance_record.dart';
import '../../data/models/travel_history_models.dart';
import '../../data/models/trip_plan.dart';
import '../../data/models/vehicle_document.dart';
import '../../data/models/vehicle_profile.dart';
import '../../data/repositories/local_checklist_repository.dart';
import '../../data/repositories/local_finance_repository.dart';
import '../../data/repositories/local_journal_repository.dart';
import '../../data/repositories/local_maintenance_repository.dart';
import '../../data/repositories/local_reminder_repository.dart';
import '../../data/repositories/local_route_preview_repository.dart';
import '../../data/repositories/local_travel_history_repository.dart';
import '../../data/repositories/local_trip_repository.dart';
import '../../data/repositories/local_vehicle_document_repository.dart';
import '../../data/repositories/local_vehicle_profile_repository.dart';

enum RestoreStrategy {
  replaceAll,
  merge,
}

class BackupOptions {
  const BackupOptions({
    this.outputDirectory,
    this.includeFiles = true,
    this.createdAt,
    this.onProgress,
    this.shouldCancel,
  });

  final Directory? outputDirectory;
  final bool includeFiles;
  final DateTime? createdAt;
  final void Function(double progress)? onProgress;
  final bool Function()? shouldCancel;
}

class BackupResult {
  const BackupResult({
    required this.path,
    required this.manifest,
    required this.recordCount,
    required this.fileCount,
    required this.missingFiles,
  });

  final String path;
  final BackupManifest manifest;
  final int recordCount;
  final int fileCount;
  final List<String> missingFiles;
}

class BackupCancelledException implements Exception {
  const BackupCancelledException();

  @override
  String toString() => 'Backup cancelled';
}

class BackupInspection {
  const BackupInspection({
    required this.isValid,
    required this.manifest,
    required this.recordCounts,
    required this.fileCount,
    required this.missingFiles,
    required this.errors,
    this.archiveSha256,
  });

  final bool isValid;
  final BackupManifest? manifest;
  final Map<String, int> recordCounts;
  final int fileCount;
  final List<String> missingFiles;
  final List<String> errors;
  // Exact bytes used for this preview; valid user selections are bound to it.
  final String? archiveSha256;
}

class BackupInputChangedException implements Exception {
  const BackupInputChangedException();
}

class RestoreResult {
  const RestoreResult({
    required this.strategy,
    required this.restoredRecords,
    required this.skippedRecords,
    required this.conflicts,
    required this.automaticBackupPath,
  });

  final RestoreStrategy strategy;
  final int restoredRecords;
  final int skippedRecords;
  final int conflicts;
  final String automaticBackupPath;
}

class BackupManifest {
  const BackupManifest({
    required this.format,
    required this.schemaVersion,
    required this.appVersion,
    required this.createdAt,
    required this.files,
  });

  final String format;
  final int schemaVersion;
  final String appVersion;
  final DateTime createdAt;
  final List<BackupManifestFile> files;

  Map<String, Object?> toMap() {
    return {
      'format': format,
      'schemaVersion': schemaVersion,
      'appVersion': appVersion,
      'createdAt': createdAt.toIso8601String(),
      'files': files.map((file) => file.toMap()).toList(),
    };
  }

  factory BackupManifest.fromMap(Map<String, Object?> map) {
    return BackupManifest(
      format: map['format'] as String? ?? '',
      schemaVersion: (map['schemaVersion'] as num?)?.toInt() ?? 0,
      appVersion: map['appVersion'] as String? ?? '',
      createdAt: DateTime.parse(map['createdAt'] as String),
      files: (map['files'] as List<dynamic>? ?? const [])
          .map((file) => BackupManifestFile.fromMap(
                Map<String, Object?>.from(file as Map),
              ))
          .toList(growable: false),
    );
  }
}

class BackupManifestFile {
  const BackupManifestFile({
    required this.path,
    required this.sha256,
    required this.size,
    this.sourcePath,
  });

  final String path;
  final String sha256;
  final int size;
  final String? sourcePath;

  Map<String, Object?> toMap() {
    return {
      'path': path,
      'sha256': sha256,
      'size': size,
      if (sourcePath != null) 'sourcePath': sourcePath,
    };
  }

  factory BackupManifestFile.fromMap(Map<String, Object?> map) {
    return BackupManifestFile(
      path: map['path'] as String,
      sha256: map['sha256'] as String,
      size: (map['size'] as num?)?.toInt() ?? 0,
      sourcePath: map['sourcePath'] as String?,
    );
  }
}

abstract interface class BackupCipher {
  Future<File> encrypt(File source, String password);
  Future<File> decrypt(File source, String password);
}

abstract interface class BackupService {
  Future<BackupResult> createBackup(BackupOptions options);
  Future<BackupInspection> inspectBackup(String path);
  Future<RestoreResult> restoreBackup(
    String path,
    RestoreStrategy strategy, {
    String? expectedArchiveSha256,
  });
}

class DataBackupService implements BackupService {
  DataBackupService({
    VehicleProfileRepository? profileRepository,
    TripRepository? tripRepository,
    ChecklistRepository? checklistRepository,
    JournalRepository? journalRepository,
    MaintenanceRepository? maintenanceRepository,
    VehicleDocumentRepository? documentRepository,
    FinanceRepository? financeRepository,
    TravelHistoryRepository? travelHistoryRepository,
    TravelHistoryService? travelHistoryService,
    ReminderRepository? reminderRepository,
    RoutePreviewRepository? routeRepository,
    UserStateBackupService? userStateBackupService,
    DataIntegrityService? integrityService,
    DocumentStorageService? fileStorageService,
    Directory? recoveryDirectory,
    Future<void> Function()? recoveryReconcile,
    String appVersion = '0.1.0',
  })  : _profileRepository =
            profileRepository ?? LocalVehicleProfileRepository(),
        _tripRepository = tripRepository ?? LocalTripRepository(),
        _checklistRepository =
            checklistRepository ?? LocalChecklistRepository(),
        _journalRepository = journalRepository ?? LocalJournalRepository(),
        _maintenanceRepository =
            maintenanceRepository ?? LocalMaintenanceRepository(),
        _documentRepository =
            documentRepository ?? LocalVehicleDocumentRepository(),
        _financeRepository = financeRepository ?? LocalFinanceRepository(),
        _travelHistoryRepository =
            travelHistoryRepository ?? LocalTravelHistoryRepository(),
        _travelHistoryService = travelHistoryService ??
            TravelHistoryService(
              repository:
                  travelHistoryRepository ?? LocalTravelHistoryRepository(),
            ),
        _reminderRepository = reminderRepository ?? LocalReminderRepository(),
        _routeRepository = routeRepository ?? LocalRoutePreviewRepository(),
        _userStateBackupService =
            userStateBackupService ?? UserStateBackupService(),
        _integrityService = integrityService ??
            DataIntegrityService(
              tripRepository: tripRepository,
              financeRepository: financeRepository,
              journalRepository: journalRepository,
              documentRepository: documentRepository,
              maintenanceRepository: maintenanceRepository,
              travelHistoryRepository: travelHistoryRepository,
              reminderRepository: reminderRepository,
              routeRepository: routeRepository,
            ),
        _fileStorageService =
            fileStorageService ?? createDocumentStorageService(),
        _recoveryDirectoryOverride = recoveryDirectory,
        _recoveryReconcile = recoveryReconcile,
        _appVersion = appVersion;

  static const format = 'camperboss-backup';
  static const schemaVersion = 3;
  static const _supportedSchemaVersions = {1, 2, 3};
  static const maxArchiveFileBytes = 256 * 1024 * 1024;
  static const maxArchiveEntries = 5000;
  static const maxArchiveEntryBytes = 128 * 1024 * 1024;
  static const maxExpandedArchiveBytes = 768 * 1024 * 1024;
  static const maxStructuredPayloadBytes = 16 * 1024 * 1024;

  final VehicleProfileRepository _profileRepository;
  final TripRepository _tripRepository;
  final ChecklistRepository _checklistRepository;
  final JournalRepository _journalRepository;
  final MaintenanceRepository _maintenanceRepository;
  final VehicleDocumentRepository _documentRepository;
  final FinanceRepository _financeRepository;
  final TravelHistoryRepository _travelHistoryRepository;
  final TravelHistoryService _travelHistoryService;
  final ReminderRepository _reminderRepository;
  final RoutePreviewRepository _routeRepository;
  final UserStateBackupService _userStateBackupService;
  final DataIntegrityService _integrityService;
  final DocumentStorageService _fileStorageService;
  final Directory? _recoveryDirectoryOverride;
  final Future<void> Function()? _recoveryReconcile;
  final String _appVersion;

  static const restoreJournalFileName =
      'camperboss_restore_journal.json';

  @override
  Future<BackupResult> createBackup(BackupOptions options) async {
    final createdAt = options.createdAt ?? DateTime.now();
    final snapshot = await _loadSnapshot();
    final payloads = _buildDataPayloads(snapshot);
    final sourcePaths = options.includeFiles
        ? (_collectFilePaths(snapshot)
            .where((path) => path.isNotEmpty)
            .toSet()
            .toList()
          ..sort())
        : <String>[];
    final missingFiles = <String>[];
    final manifestFiles = <BackupManifestFile>[];

    final outputDirectory =
        options.outputDirectory ?? await _defaultDirectory();
    await outputDirectory.create(recursive: true);
    final fileName = 'camperboss_backup_${_dateStamp(createdAt)}.zip';
    final output = await _uniqueFile(outputDirectory, fileName);
    final stage =
        await Directory.systemTemp.createTemp('camperboss_backup_stage_');
    final encoder = ZipFileEncoder();
    var encoderOpened = false;
    var fileCount = 0;
    var completed = 0;
    var expandedBytes = 0;
    final totalEntries = payloads.length + sourcePaths.length + 1;
    if (totalEntries > maxArchiveEntries) {
      throw StateError('Backup contains too many archive entries');
    }
    final totalWork = totalEntries;

    void checkCancelled() {
      if (options.shouldCancel?.call() == true) {
        throw const BackupCancelledException();
      }
    }

    void reportProgress() {
      options.onProgress?.call(
        totalWork == 0 ? 1 : (completed / totalWork).clamp(0.0, 1.0),
      );
    }

    try {
      checkCancelled();
      encoder.create(output.path);
      encoderOpened = true;

      var payloadIndex = 0;
      for (final entry in payloads.entries) {
        checkCancelled();
        final staged = File(
          p.join(stage.path, 'payload_${payloadIndex++}.json'),
        );
        await staged.writeAsString(
          _prettyJson(entry.value),
          encoding: utf8,
          flush: true,
        );
        final payloadBytes = await staged.length();
        _checkCreateEntryBounds(
          payloadBytes,
          expandedBytes,
          entry.key,
          structured: true,
        );
        expandedBytes += payloadBytes;
        manifestFiles.add(
          await _manifestFileFromDisk(staged, entry.key),
        );
        await encoder.addFile(staged, entry.key);
        completed++;
        reportProgress();
      }

      for (final filePath in sourcePaths) {
        checkCancelled();
        final file = File(filePath);
        if (!await file.exists()) {
          missingFiles.add(filePath);
          completed++;
          reportProgress();
          continue;
        }
        final backupPath = _backupPathForFile(filePath);
        final sourceBytes = await file.length();
        _checkCreateEntryBounds(
          sourceBytes,
          expandedBytes,
          backupPath,
        );
        expandedBytes += sourceBytes;
        manifestFiles.add(
          await _manifestFileFromDisk(
            file,
            backupPath,
            sourcePath: filePath,
          ),
        );
        await encoder.addFile(file, backupPath);
        fileCount++;
        completed++;
        reportProgress();
      }

      checkCancelled();
      final manifest = BackupManifest(
        format: format,
        schemaVersion: schemaVersion,
        appVersion: _appVersion,
        createdAt: createdAt,
        files: manifestFiles..sort((a, b) => a.path.compareTo(b.path)),
      );
      final manifestFile = File(p.join(stage.path, 'manifest.json'));
      await manifestFile.writeAsString(
        _prettyJson(manifest.toMap()),
        encoding: utf8,
        flush: true,
      );
      final manifestBytes = await manifestFile.length();
      _checkCreateEntryBounds(
        manifestBytes,
        expandedBytes,
        'manifest.json',
        structured: true,
      );
      expandedBytes += manifestBytes;
      await encoder.addFile(manifestFile, 'manifest.json');
      completed++;
      reportProgress();

      await encoder.close();
      encoderOpened = false;
      if (await output.length() > maxArchiveFileBytes) {
        throw StateError(
          'Backup exceeds the maximum supported archive size',
        );
      }
      options.onProgress?.call(1);

      return BackupResult(
        path: output.path,
        manifest: manifest,
        recordCount: snapshot.recordCount,
        fileCount: fileCount,
        missingFiles: missingFiles,
      );
    } catch (_) {
      if (encoderOpened) {
        try {
          await encoder.close();
        } catch (_) {
          // The incomplete archive is deleted below.
        }
      }
      if (await output.exists()) {
        await output.delete();
      }
      rethrow;
    } finally {
      if (await stage.exists()) {
        await stage.delete(recursive: true);
      }
    }
  }

  @override
  Future<BackupInspection> inspectBackup(String path) async {
    try {
      return await _withSelectedSnapshot(path, (snapshot, digest) {
        return _inspectSnapshot(snapshot.path, archiveSha256: digest);
      });
    } catch (error) {
      // Selection/copy/read failures must not produce an actionable preview.
      return BackupInspection(
        isValid: false,
        manifest: null,
        recordCounts: const {},
        fileCount: 0,
        missingFiles: const [],
        errors: [error is StateError ? error.message.toString() : 'Backup file is unreadable'],
      );
    }
  }

  Future<BackupInspection> _inspectSnapshot(
    String path, {
    String? archiveSha256,
  }) async {
    final errors = <String>[];
    final archiveFile = File(path);
    if (!await archiveFile.exists()) {
      return const BackupInspection(
        isValid: false,
        manifest: null,
        recordCounts: {},
        fileCount: 0,
        missingFiles: [],
        errors: ['Backup file does not exist'],
      );
    }
    if (await archiveFile.length() > maxArchiveFileBytes) {
      return const BackupInspection(
        isValid: false,
        manifest: null,
        recordCounts: {},
        fileCount: 0,
        missingFiles: [],
        errors: ['Backup exceeds the maximum supported archive size'],
      );
    }
    final missingFiles = <String>[];
    BackupManifest? manifest;
    Archive? archive;
    InputFileStream? archiveInput;

    try {
      archiveInput = InputFileStream(path);
      archive = ZipDecoder().decodeStream(archiveInput);
      _validateArchiveBounds(archive);
    } catch (_) {
      archiveInput?.closeSync();
      return BackupInspection(
        isValid: false,
        manifest: null,
        recordCounts: const {},
        fileCount: 0,
        missingFiles: const [],
        errors: const ['Archive is not a valid ZIP file'],
      );
    }

    final manifestFile = archive.findFile('manifest.json');
    if (manifestFile == null) {
      errors.add('manifest.json is missing');
    } else {
      try {
        final decodedManifest =
            _decodeStructuredArchiveFile(manifestFile, 'manifest.json');
        manifest = BackupManifest.fromMap(
          Map<String, Object?>.from(decodedManifest as Map),
        );
      } catch (_) {
        errors.add('manifest.json is malformed');
      }
    }

    if (manifest != null) {
      if (manifest.format != format) errors.add('Unsupported backup format');
      if (!_supportedSchemaVersions.contains(manifest.schemaVersion)) {
        errors.add('Unsupported schema version');
      }
      final seenPaths = <String>{};
      final seenSources = <String>{};
      for (final entry in manifest.files) {
        final normalizedPath = p.posix.normalize(entry.path);
        if (entry.path != normalizedPath ||
            entry.path.contains('\\') ||
            p.posix.isAbsolute(entry.path) ||
            normalizedPath.startsWith('../') ||
            normalizedPath == '..' ||
            !seenPaths.add(normalizedPath)) {
          errors.add('Unsafe or duplicate manifest path: ${entry.path}');
          continue;
        }
        final sourcePath = entry.sourcePath;
        if (sourcePath != null &&
            sourcePath.isNotEmpty &&
            !seenSources.add(sourcePath)) {
          errors.add('Duplicate source path in manifest: $sourcePath');
          continue;
        }
        final archived = archive.findFile(entry.path);
        if (archived == null) {
          missingFiles.add(entry.path);
          continue;
        }
        final actual = _sha256ArchiveFile(archived);
        if (actual != entry.sha256) {
          errors.add('Hash mismatch: ${entry.path}');
        }
      }

      if (manifest.schemaVersion == schemaVersion) {
        final declaredPaths =
            manifest.files.map((entry) => entry.path).toList(growable: false);
        for (final requiredPath in _dataPaths) {
          final manifestCount =
              declaredPaths.where((path) => path == requiredPath).length;
          final archiveCount = archive.files
              .where(
                (file) =>
                    file.isFile &&
                    file.name == requiredPath,
              )
              .length;
          if (manifestCount != 1) {
            errors.add(
              'Required data payload must appear exactly once in manifest: '
              '$requiredPath',
            );
          }
          if (archiveCount != 1) {
            errors.add(
              'Required data payload must appear exactly once in archive: '
              '$requiredPath',
            );
          }
        }
      }
    }

    final recordCounts = <String, int>{};
    for (final dataPath in _dataPaths) {
      final file = archive.findFile(dataPath);
      if (file == null) continue;
      try {
        final decoded = _decodeStructuredArchiveFile(file, dataPath);
        recordCounts[dataPath] = decoded is List ? decoded.length : 0;
      } catch (_) {
        errors.add('Malformed data file: $dataPath');
      }
    }

    final fileCount = archive.files
        .where((file) => file.isFile && file.name.startsWith('files/'))
        .length;

    archiveInput.closeSync();
    return BackupInspection(
      isValid: errors.isEmpty && missingFiles.isEmpty,
      manifest: manifest,
      recordCounts: recordCounts,
      fileCount: fileCount,
      missingFiles: missingFiles,
      errors: errors,
      archiveSha256: errors.isEmpty && missingFiles.isEmpty ? archiveSha256 : null,
    );
  }

  @override
  Future<RestoreResult> restoreBackup(
    String path,
    RestoreStrategy strategy, {
    String? expectedArchiveSha256,
  }) {
    return _withSelectedSnapshot(path, (snapshot, digest) {
      // A user-approved preview cannot authorize a different valid archive.
      // Compare before any canonical read, safety backup or mutation.
      if (expectedArchiveSha256 != null && digest != expectedArchiveSha256) {
        throw const BackupInputChangedException();
      }
      return _restoreValidatedSnapshot(snapshot.path, strategy);
    });
  }

  Future<T> _withSelectedSnapshot<T>(
    String path,
    Future<T> Function(File snapshot, String digest) action,
  ) async {
    // The chosen file may change while the automatic safety backup is built.
    // Validate and restore only a unique copy in our private temporary area,
    // never reopen the user's mutable selection after validation.
    final parent = _recoveryDirectoryOverride ?? await getTemporaryDirectory();
    await parent.create(recursive: true);
    final stage = await parent.createTemp('camperboss_restore_input_');
    try {
      final snapshot = File(p.join(stage.path, 'selected.zip'));
      await _snapshotRestoreInput(File(path), snapshot);
      // Hash the closed private copy, i.e. the exact bytes that will be inspected.
      final digest = (await sha256.bind(snapshot.openRead()).first).toString();
      return await action(snapshot, digest);
    } finally {
      try {
        await stage.delete(recursive: true);
      } catch (_) {
        // Only our temporary copy may remain. Cleanup must not affect the
        // source file or turn an already committed restore into a failure.
      }
    }
  }

  Future<void> _snapshotRestoreInput(File source, File snapshot) async {
    if (!await source.exists()) {
      throw StateError('Backup file does not exist');
    }
    if (await source.length() > maxArchiveFileBytes) {
      throw StateError('Backup exceeds the maximum supported archive size');
    }

    var copiedBytes = 0;
    final sink = snapshot.openWrite();
    try {
      // Retain the same size bound even if the source grows after the
      // initial length check. addStream handles bounded stream backpressure.
      await sink.addStream(source.openRead().map((chunk) {
        copiedBytes += chunk.length;
        if (copiedBytes > maxArchiveFileBytes) {
          throw StateError('Backup exceeds the maximum supported archive size');
        }
        return chunk;
      }));
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  Future<RestoreResult> _restoreValidatedSnapshot(
    String path,
    RestoreStrategy strategy,
  ) async {
    final inspection = await _inspectSnapshot(path);
    if (!inspection.isValid) {
      throw StateError('Backup is not valid: ${inspection.errors.join(', ')}');
    }

    final recoveryDirectory = await _restoreRecoveryDirectory();
    final automaticBackup = await createBackup(
      BackupOptions(
        outputDirectory: recoveryDirectory,
        includeFiles: true,
        createdAt: DateTime.now(),
      ),
    );
    if (automaticBackup.missingFiles.isNotEmpty) {
      throw StateError(
        'Safety backup is incomplete; restore aborted before mutating data. '
        'Missing files: ${automaticBackup.missingFiles.join(', ')}',
      );
    }
    final archiveInput = InputFileStream(path);
    _MaterializedRestore? materialized;
    var journalWritten = false;
    var canonicalMutationStarted = false;
    try {
      final archive = ZipDecoder().decodeStream(archiveInput);
      _validateArchiveBounds(archive);
      final snapshot = _snapshotFromArchive(archive);

      // Persist recovery intent before durable restore media is materialized.
      await _writeRestoreJournal(automaticBackup, strategy);
      journalWritten = true;

      materialized = await _materializeSnapshotFiles(
        archive,
        inspection.manifest!,
        snapshot,
      );

      canonicalMutationStarted = true;

      final result = strategy == RestoreStrategy.replaceAll
          ? await _replaceAll(materialized.snapshot)
          : await _merge(materialized.snapshot);

      await _cleanupUnreferencedMaterializedFiles(materialized);
      final integrity = await _integrityService.audit();
      if (!integrity.isClean) {
        throw StateError(
          'Restored data failed integrity audit: '
          '${integrity.issues.map((item) => item.code).toSet().join(', ')}',
        );
      }

      // A successful commit is complete only after the durable recovery marker
      // is removed; otherwise startup would intentionally roll it back.
      await _clearRestoreJournal();

      return RestoreResult(
        strategy: strategy,
        restoredRecords: result.restored,
        skippedRecords: result.skipped,
        conflicts: result.conflicts,
        automaticBackupPath: automaticBackup.path,
      );
    } catch (error, stackTrace) {
      if (materialized != null) {
        try {
          await _fileStorageService.deleteFiles(materialized.copiedPaths);
        } catch (_) {
          // Best effort. Recovery cleanup scans all managed files below.
        }
      }

      if (canonicalMutationStarted) {
        try {
          await _restoreSafetySnapshot(automaticBackup);
        } catch (rollbackError) {
          // Canonical rollback did not complete: retain the journal so startup
          // recovery can retry from the durable safety snapshot.
          throw StateError(
            'Restore failed and automatic rollback failed. '
            'Safety backup: ${automaticBackup.path}. '
            'Rollback error: $rollbackError',
          );
        }

        // Canonical data is safe again. Clear the marker before derived
        // reconciliation so reminder failures cannot replay stale data later.
        await _clearRestoreJournal();
        try {
          await _cleanupUnreferencedManagedFiles();
        } catch (_) {
          // Orphan media cleanup is best-effort after canonical rollback.
        }
        try {
          await _recoveryReconcile?.call();
        } catch (_) {
          // AppSystemServices retries derived reminders after recovery.
        }
      } else if (journalWritten) {
        // Canonical data was not mutated, but media copying may have started.
        try {
          await _cleanupUnreferencedManagedFiles();
        } catch (_) {
          // Current canonical references remain authoritative.
        }
        await _clearRestoreJournal();
      }

      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      archiveInput.closeSync();
    }
  }

  Future<bool> recoverInterruptedRestore() async {
    final journal = await _restoreJournalFile();
    if (!await journal.exists()) return false;

    Map<String, Object?> payload;
    try {
      payload = Map<String, Object?>.from(
        jsonDecode(await journal.readAsString()) as Map,
      );
    } catch (error) {
      throw StateError('Restore recovery journal is malformed: $error');
    }

    final safetyPath = payload['safetyBackupPath'] as String?;
    if (safetyPath == null || safetyPath.trim().isEmpty) {
      throw StateError('Restore recovery journal has no safety backup path');
    }

    // The recovery journal points at our own app-private safety archive,
    // not a mutable user selection or an interactive preview.
    final inspection = await _inspectSnapshot(safetyPath);
    if (!inspection.isValid || inspection.manifest == null) {
      throw StateError(
        'Interrupted restore cannot recover from invalid safety backup: '
        '${inspection.errors.join(', ')}',
      );
    }

    final backup = BackupResult(
      path: safetyPath,
      manifest: inspection.manifest!,
      recordCount:
          inspection.recordCounts.values.fold<int>(0, (sum, value) => sum + value),
      fileCount: inspection.fileCount,
      missingFiles: inspection.missingFiles,
    );
    await _restoreSafetySnapshot(backup);

    // Canonical rollback succeeded. Clear the marker first so a derived
    // reminder failure can never cause a second rollback on next launch.
    await _clearRestoreJournal();
    try {
      await _cleanupUnreferencedManagedFiles();
    } catch (_) {
      // Orphan cleanup is repairable and must not brick startup.
    }
    try {
      await _recoveryReconcile?.call();
    } catch (_) {
      // AppSystemServices retries reminder reconciliation after the gate.
    }
    return true;
  }

  Future<Directory> _restoreRecoveryDirectory() async {
    final override = _recoveryDirectoryOverride;
    if (override != null) {
      await override.create(recursive: true);
      return override;
    }
    final support = await getApplicationSupportDirectory();
    final directory = Directory(
      p.join(support.path, 'camperboss', 'restore_recovery'),
    );
    await directory.create(recursive: true);
    return directory;
  }

  Future<File> _restoreJournalFile() async {
    final directory = await _restoreRecoveryDirectory();
    return File(p.join(directory.path, restoreJournalFileName));
  }

  Future<void> _writeRestoreJournal(
    BackupResult backup,
    RestoreStrategy strategy,
  ) async {
    final journal = await _restoreJournalFile();
    final staged = File('${journal.path}.tmp');
    await staged.writeAsString(
      jsonEncode({
        'format': format,
        'schemaVersion': schemaVersion,
        'strategy': strategy.name,
        'safetyBackupPath': backup.path,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      }),
      flush: true,
    );
    if (await journal.exists()) {
      await journal.delete();
    }
    await staged.rename(journal.path);
  }

  Future<void> _clearRestoreJournal() async {
    final journal = await _restoreJournalFile();
    if (await journal.exists()) {
      await journal.delete();
    }
  }

  Future<void> _cleanupUnreferencedManagedFiles() async {
    final managed = await _fileStorageService.listManagedFiles();
    if (managed.isEmpty) return;

    final current = await _loadSnapshot();
    final referenced = _collectFilePaths(current).toSet();
    final orphaned = managed.where((path) => !referenced.contains(path));
    await _fileStorageService.deleteFiles(orphaned);
  }

  Future<void> _restoreSafetySnapshot(BackupResult backup) async {
    final archiveInput = InputFileStream(backup.path);
    try {
      final archive = ZipDecoder().decodeStream(archiveInput);
      _validateArchiveBounds(archive);
      final snapshot = _snapshotFromArchive(archive);
      final materialized = await _materializeSnapshotFiles(
        archive,
        backup.manifest,
        snapshot,
      );
      try {
        await _replaceAll(materialized.snapshot);
      } catch (_) {
        try {
          await _fileStorageService.deleteFiles(materialized.copiedPaths);
        } catch (_) {
          // Rollback state remains authoritative even if orphan cleanup fails.
        }
        rethrow;
      }
    } finally {
      archiveInput.closeSync();
    }
  }

  Future<File> exportVehiclePdf({Directory? outputDirectory}) async {
    final snapshot = await _loadSnapshot();
    final doc = pw.Document();
    final profile = snapshot.profile;
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        build: (_) => [
          pw.Header(level: 0, text: 'CamperBoss vehicle export'),
          if (profile != null) ...[
            pw.Text('${profile.brand} ${profile.model}'),
            pw.Text('${profile.vehicleType} - ${profile.year}'),
            pw.Text(
              'Dimensions: ${profile.length} x ${profile.width} x ${profile.height} m',
            ),
            pw.Text('Mileage: ${profile.mileage} km'),
          ] else
            pw.Text('No vehicle profile saved.'),
          pw.SizedBox(height: 16),
          pw.Header(level: 1, text: 'Maintenance'),
          _pdfTable(
            ['Date', 'Title', 'Km', 'Cost'],
            snapshot.maintenance
                .map((item) => [
                      _date(item.date),
                      item.title,
                      item.mileage.toStringAsFixed(0),
                      item.cost?.toStringAsFixed(2) ?? '',
                    ])
                .toList(),
          ),
        ],
      ),
    );
    return _writeExport(
      outputDirectory: outputDirectory,
      fileName: 'camperboss_vehicle.pdf',
      bytes: await doc.save(),
    );
  }

  Future<File> exportTripPdf(
    int tripId, {
    Directory? outputDirectory,
  }) async {
    final snapshot = await _loadSnapshot();
    final matchingTrips = snapshot.trips.where((item) => item.id == tripId);
    final trip = matchingTrips.isEmpty ? null : matchingTrips.first;
    if (trip == null) throw StateError('Trip not found');
    final bookings = snapshot.bookings.where((item) => item.tripId == tripId);
    final expenses = snapshot.expenses.where((item) => item.tripId == tripId);
    final fuel = snapshot.fuelEntries.where((item) => item.tripId == tripId);
    final matchingBudgets =
        snapshot.budgets.where((item) => item.tripId == tripId);
    final budget = matchingBudgets.isEmpty ? null : matchingBudgets.first;

    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        build: (_) => [
          pw.Header(level: 0, text: trip.title),
          pw.Text(trip.summary),
          if (trip.startDate != null || trip.endDate != null)
            pw.Text(
                '${_optionalDate(trip.startDate)} - ${_optionalDate(trip.endDate)}'),
          if (trip.stages.isNotEmpty) ...[
            pw.Header(level: 1, text: 'Stages'),
            ...trip.stages.map((stage) => pw.Bullet(text: stage)),
          ],
          pw.Header(level: 1, text: 'Budget'),
          pw.Text('Planned: ${budget?.plannedAmountMinor ?? 0} minor units'),
          pw.Text(
            'Spent: ${expenses.fold<int>(0, (sum, item) => sum + item.amountMinor) + fuel.fold<int>(0, (sum, item) => sum + item.totalCostMinor)} minor units',
          ),
          pw.Header(level: 1, text: 'Bookings'),
          _pdfTable(
            ['Date', 'Title', 'Type', 'Cost'],
            bookings
                .map((item) => [
                      _optionalDate(item.startsAt),
                      item.title,
                      item.type.name,
                      item.costMinor?.toString() ?? '',
                    ])
                .toList(),
          ),
          if (trip.notes != null) ...[
            pw.Header(level: 1, text: 'Notes'),
            pw.Text(trip.notes!),
          ],
        ],
      ),
    );
    return _writeExport(
      outputDirectory: outputDirectory,
      fileName: 'camperboss_trip_$tripId.pdf',
      bytes: await doc.save(),
    );
  }

  Future<Map<String, File>> exportCsv({Directory? outputDirectory}) async {
    final snapshot = await _loadSnapshot();
    return {
      'fuel': await _writeExport(
        outputDirectory: outputDirectory,
        fileName: 'camperboss_fuel.csv',
        bytes: utf8.encode(_csv([
          [
            'id',
            'vehicle_id',
            'trip_id',
            'date',
            'odometer_km',
            'volume_ml',
            'total_cost_minor',
            'currency_code'
          ],
          for (final item in snapshot.fuelEntries)
            [
              item.id,
              item.vehicleId,
              item.tripId ?? '',
              item.date.toIso8601String(),
              item.odometerKm,
              item.volumeMilliLitres,
              item.totalCostMinor,
              item.currencyCode,
            ],
        ])),
      ),
      'expenses': await _writeExport(
        outputDirectory: outputDirectory,
        fileName: 'camperboss_expenses.csv',
        bytes: utf8.encode(_csv([
          [
            'id',
            'scope',
            'trip_id',
            'vehicle_id',
            'category',
            'amount_minor',
            'currency_code',
            'occurred_at'
          ],
          for (final item in snapshot.expenses)
            [
              item.id,
              item.scope.name,
              item.tripId ?? '',
              item.vehicleId ?? '',
              item.category.name,
              item.amountMinor,
              item.currencyCode,
              item.occurredAt.toIso8601String(),
            ],
        ])),
      ),
      'maintenance': await _writeExport(
        outputDirectory: outputDirectory,
        fileName: 'camperboss_maintenance.csv',
        bytes: utf8.encode(_csv([
          ['id', 'category', 'title', 'date', 'mileage', 'cost', 'provider'],
          for (final item in snapshot.maintenance)
            [
              item.id ?? '',
              item.category,
              item.title,
              item.date.toIso8601String(),
              item.mileage,
              item.cost ?? '',
              item.provider ?? '',
            ],
        ])),
      ),
    };
  }

  Future<_BackupSnapshot> _loadSnapshot() async {
    final profile = await _profileRepository.loadProfile();
    final trips = await _tripRepository.listTrips();
    final budgets = <TripBudget>[];
    for (final trip in trips) {
      final id = trip.id;
      if (id == null) continue;
      final budget = await _financeRepository.loadTripBudget(id);
      if (budget != null) budgets.add(budget);
    }
    return _BackupSnapshot(
      profile: profile,
      reminderSettings: await _reminderRepository.loadSettings(),
      userState: await _userStateBackupService.capture(),
      trips: trips,
      checklist: await _checklistRepository.listItems(),
      journal: await _journalRepository.listEntries(),
      maintenance: await _maintenanceRepository.listRecords(),
      documents: await _documentRepository.listDocuments(),
      expenses: await _financeRepository.listExpenses(),
      fuelEntries: await _financeRepository.listFuelEntries(),
      budgets: budgets,
      bookings: await _financeRepository.listBookings(),
      tracks: await _travelHistoryRepository.listTracks(),
      memories: await _travelHistoryRepository.listMemories(),
    );
  }

  Map<String, Object?> _buildDataPayloads(_BackupSnapshot snapshot) {
    return {
      'data/vehicles.json': [
        if (snapshot.profile != null) snapshot.profile!.toMap(),
      ],
      'data/trips.json': snapshot.trips.map((item) => item.toMap()).toList(),
      'data/checklist.json':
          snapshot.checklist.map((item) => item.toMap()).toList(),
      'data/journal.json':
          snapshot.journal.map((item) => item.toMap()).toList(),
      'data/maintenance.json':
          snapshot.maintenance.map((item) => item.toMap()).toList(),
      'data/documents.json':
          snapshot.documents.map((item) => item.toMap()).toList(),
      'data/expenses.json':
          snapshot.expenses.map((item) => item.toMap()).toList(),
      'data/fuel.json':
          snapshot.fuelEntries.map((item) => item.toMap()).toList(),
      'data/budgets.json':
          snapshot.budgets.map((item) => item.toMap()).toList(),
      'data/bookings.json':
          snapshot.bookings.map((item) => item.toMap()).toList(),
      'data/gpx_tracks.json':
          snapshot.tracks.map((item) => item.toMap()).toList(),
      'data/travel_memories.json':
          snapshot.memories.map((item) => item.toMap()).toList(),
      'data/settings.json': [
        {
          if (snapshot.reminderSettings != null)
            'reminderSettings': snapshot.reminderSettings!.toMap(),
          if (snapshot.userState != null) 'keyValues': snapshot.userState,
        },
      ],
    };
  }

  _BackupSnapshot _snapshotFromArchive(Archive archive) {
    List<Map<String, Object?>> rows(String name) {
      final file = archive.findFile(name);
      if (file == null) return const [];
      final decoded =
          _decodeStructuredArchiveFile(file, name) as List<dynamic>;
      return decoded
          .map((item) => Map<String, Object?>.from(item as Map))
          .toList(growable: false);
    }

    final vehicles = rows('data/vehicles.json');
    final settingsRows = rows('data/settings.json');
    final settings = settingsRows.isEmpty ? null : settingsRows.first;
    final rawReminderSettings = settings?['reminderSettings'];
    final rawKeyValues = settings?['keyValues'];
    return _BackupSnapshot(
      profile: vehicles.isEmpty ? null : VehicleProfile.fromMap(vehicles.first),
      reminderSettings: rawReminderSettings is Map
          ? ReminderSettings.fromMap(
              Map<String, Object?>.from(rawReminderSettings),
            )
          : null,
      userState: rawKeyValues is Map
          ? rawKeyValues.map(
              (key, value) => MapEntry(key.toString(), value.toString()),
            )
          : null,
      trips: rows('data/trips.json').map(TripPlan.fromMap).toList(),
      checklist:
          rows('data/checklist.json').map(CamperChecklistItem.fromMap).toList(),
      journal: rows('data/journal.json').map(JournalEntry.fromMap).toList(),
      maintenance:
          rows('data/maintenance.json').map(MaintenanceRecord.fromMap).toList(),
      documents:
          rows('data/documents.json').map(VehicleDocument.fromMap).toList(),
      expenses: rows('data/expenses.json').map(Expense.fromMap).toList(),
      fuelEntries: rows('data/fuel.json').map(FuelEntry.fromMap).toList(),
      budgets: rows('data/budgets.json').map(TripBudget.fromMap).toList(),
      bookings: rows('data/bookings.json').map(TripBooking.fromMap).toList(),
      tracks: rows('data/gpx_tracks.json').map(GpxTrack.fromMap).toList(),
      memories:
          rows('data/travel_memories.json').map(TravelMemory.fromMap).toList(),
    );
  }

  Future<_MaterializedRestore> _materializeSnapshotFiles(
    Archive archive,
    BackupManifest manifest,
    _BackupSnapshot snapshot,
  ) async {
    final sourceToArchive = <String, String>{
      for (final entry in manifest.files)
        if (entry.sourcePath != null && entry.sourcePath!.isNotEmpty)
          entry.sourcePath!: entry.path,
    };
    final legacyByBasename = <String, List<String>>{};
    if (manifest.schemaVersion == 1) {
      for (final entry in manifest.files.where(
        (entry) => entry.path.startsWith('files/'),
      )) {
        legacyByBasename
            .putIfAbsent(p.basename(entry.path), () => <String>[])
            .add(entry.path);
      }
    }

    final copiedPaths = <String>[];
    final remap = <String, String>{};
    final stage =
        await Directory.systemTemp.createTemp('camperboss_restore_stage_');
    try {
      final referencedPaths = _collectFilePaths(snapshot)
          .where((path) => path.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
      for (final originalPath in referencedPaths) {
        var archivePath = sourceToArchive[originalPath];
        if (archivePath == null && manifest.schemaVersion == 1) {
          final candidates = legacyByBasename[p.basename(originalPath)];
          if (candidates != null && candidates.length == 1) {
            archivePath = candidates.single;
          }
        }
        if (archivePath == null) {
          throw StateError(
            'Backup cannot remap referenced file: $originalPath',
          );
        }

        final archived = archive.findFile(archivePath);
        if (archived == null) {
          throw StateError('Backup file missing during restore: $archivePath');
        }
        final staged = File(
          p.join(
            stage.path,
            '${remap.length}_${_safeFileName(p.basename(originalPath))}',
          ),
        );
        final output = OutputFileStream(staged.path);
        try {
          archived.writeContent(output, freeMemory: true);
        } finally {
          output.closeSync();
        }
        final privatePath =
            await _fileStorageService.copyIntoPrivateDocuments(staged.path);
        remap[originalPath] = privatePath;
        copiedPaths.add(privatePath);
      }

      return _MaterializedRestore(
        snapshot: _remapSnapshotPaths(snapshot, remap),
        copiedPaths: copiedPaths,
      );
    } catch (_) {
      await _fileStorageService.deleteFiles(copiedPaths);
      rethrow;
    } finally {
      if (stage.existsSync()) {
        await stage.delete(recursive: true);
      }
    }
  }

  _BackupSnapshot _remapSnapshotPaths(
    _BackupSnapshot snapshot,
    Map<String, String> remap,
  ) {
    String mapPath(String value) => remap[value] ?? value;
    String? mapOptionalPath(String? value) =>
        value == null ? null : mapPath(value);

    return _BackupSnapshot(
      profile: snapshot.profile,
      reminderSettings: snapshot.reminderSettings,
      userState: snapshot.userState,
      trips: snapshot.trips,
      checklist: snapshot.checklist,
      journal: snapshot.journal,
      maintenance: [
        for (final item in snapshot.maintenance)
          item.copyWith(
            attachmentPaths:
                item.attachmentPaths.map(mapPath).toList(growable: false),
          ),
      ],
      documents: [
        for (final item in snapshot.documents)
          item.copyWith(
            localFilePath: mapPath(item.localFilePath),
            thumbnailPath: mapOptionalPath(item.thumbnailPath),
            pagePaths: item.pagePaths.map(mapPath).toList(growable: false),
            pdfPath: mapOptionalPath(item.pdfPath),
          ),
      ],
      expenses: snapshot.expenses,
      fuelEntries: snapshot.fuelEntries,
      budgets: snapshot.budgets,
      bookings: snapshot.bookings,
      tracks: [
        for (final item in snapshot.tracks)
          item.copyWith(localFilePath: mapOptionalPath(item.localFilePath)),
      ],
      memories: [
        for (final item in snapshot.memories)
          item.copyWith(
            localPhotoPaths:
                item.localPhotoPaths.map(mapPath).toList(growable: false),
          ),
      ],
    );
  }

  Future<_RestoreCounters> _replaceAll(_BackupSnapshot snapshot) async {
    final current = await _loadSnapshot();
    // Route previews are derived cache and are intentionally not part of the
    // portable backup. Purge them before replacing canonical trip data so the
    // post-restore integrity audit cannot observe stale route orphans.
    for (final route in await _routeRepository.listRoutes()) {
      await _routeRepository.deleteRouteForTrip(route.tripId);
    }
    await _reminderRepository.replaceAllReminders(const []);
    for (final item in current.bookings) {
      await _financeRepository.deleteBooking(item.id);
    }
    for (final item in current.fuelEntries) {
      await _financeRepository.deleteFuelEntry(item.id);
    }
    for (final item in current.expenses) {
      await _financeRepository.deleteExpense(item.id);
    }
    for (final item in current.budgets) {
      await _financeRepository.deleteTripBudget(item.tripId);
    }
    for (final item in current.documents) {
      await _documentRepository.deleteDocument(item);
    }
    for (final item in current.maintenance) {
      final id = item.id;
      if (id != null) await _maintenanceRepository.deleteRecord(id);
    }
    for (final item in current.journal) {
      final id = item.id;
      if (id != null) await _journalRepository.deleteEntry(id);
    }
    for (final item in current.checklist) {
      final id = item.id;
      if (id != null) await _checklistRepository.deleteItem(id);
    }
    for (final item in current.trips) {
      final id = item.id;
      if (id != null) await _tripRepository.deleteTrip(id);
    }
    for (final item in current.memories) {
      await _travelHistoryService.deleteMemory(item);
    }
    for (final item in current.tracks) {
      await _travelHistoryService.deleteTrack(item);
    }
    await _profileRepository.deleteProfile();
    return _saveAll(snapshot);
  }

  Future<_RestoreCounters> _merge(_BackupSnapshot snapshot) async {
    final current = await _loadSnapshot();
    final counters = _RestoreCounters();
    // Reminders are derived from restored entities. Clear stale rows; the
    // process-wide ReminderCoordinator rebuilds them after restore.
    await _reminderRepository.replaceAllReminders(const []);
    if (snapshot.reminderSettings != null) {
      await _reminderRepository.saveSettings(snapshot.reminderSettings!);
      counters.restored++;
    }
    if (snapshot.userState != null) {
      final merged = await _userStateBackupService.mergePreservingExisting(
        snapshot.userState!,
      );
      counters.restored += merged.restored;
      counters.skipped += merged.skipped;
      counters.conflicts += merged.conflicts;
    }
    if (snapshot.profile != null) {
      final incoming = snapshot.profile!;
      final existing = current.profile;
      if (existing != null &&
          !_isIncomingNewer(incoming.updatedAt, existing.updatedAt)) {
        counters.skipped++;
        if (_canonical(incoming) != _canonical(existing)) {
          counters.conflicts++;
        }
      } else {
        await _profileRepository.saveProfile(
          existing == null ? incoming : incoming.copyWith(id: existing.id),
        );
        counters.restored++;
      }
    }

    final incomingVehicleId = snapshot.profile?.id;
    final effectiveVehicleId = current.profile?.id ?? incomingVehicleId;

    int? remapVehicleId(int? value) {
      if (value == null ||
          incomingVehicleId == null ||
          effectiveVehicleId == null ||
          value != incomingVehicleId) {
        return value;
      }
      return effectiveVehicleId;
    }

    final incomingDocuments = <VehicleDocument>[];
    for (final item in snapshot.documents) {
      if (item.vehicleId != null && incomingVehicleId == null) {
        counters.skipped++;
        counters.conflicts++;
        continue;
      }
      incomingDocuments.add(
        item.vehicleId == null
            ? item
            : item.copyWith(vehicleId: remapVehicleId(item.vehicleId)),
      );
    }

    final incomingExpenses = <Expense>[];
    for (final item in snapshot.expenses) {
      if (item.vehicleId != null && incomingVehicleId == null) {
        counters.skipped++;
        counters.conflicts++;
        continue;
      }
      incomingExpenses.add(
        item.vehicleId == null
            ? item
            : item.copyWith(vehicleId: remapVehicleId(item.vehicleId)),
      );
    }

    final incomingFuelEntries = <FuelEntry>[];
    for (final item in snapshot.fuelEntries) {
      if (incomingVehicleId == null) {
        counters.skipped++;
        counters.conflicts++;
        continue;
      }
      incomingFuelEntries.add(
        item.copyWith(vehicleId: remapVehicleId(item.vehicleId)!),
      );
    }

    final conflictingTripIds = await _mergeInt(
      incoming: snapshot.trips,
      current: current.trips,
      idOf: (item) => item.id,
      save: _tripRepository.saveTrip,
      counters: counters,
    );
    await _mergeInt(
      incoming: snapshot.checklist,
      current: current.checklist,
      idOf: (item) => item.id,
      save: _checklistRepository.saveItem,
      counters: counters,
    );
    await _mergeInt(
      incoming: snapshot.journal,
      current: current.journal,
      idOf: (item) => item.id,
      save: _journalRepository.saveEntry,
      counters: counters,
    );
    await _mergeInt(
      incoming: snapshot.maintenance,
      current: current.maintenance,
      idOf: (item) => item.id,
      save: _maintenanceRepository.saveRecord,
      counters: counters,
    );
    final conflictingDocumentIds = await _mergeInt(
      incoming: incomingDocuments,
      current: current.documents,
      idOf: (item) => item.id,
      save: _documentRepository.saveDocument,
      counters: counters,
    );
    await _mergeString(
      incoming: incomingExpenses,
      current: current.expenses,
      idOf: (item) => item.id,
      updatedAtOf: (item) => item.occurredAt,
      save: _financeRepository.saveExpense,
      shouldSkip: (item) =>
          (item.tripId != null && conflictingTripIds.contains(item.tripId)) ||
          (item.documentId != null &&
              conflictingDocumentIds.contains(item.documentId)),
      counters: counters,
    );
    await _mergeString(
      incoming: incomingFuelEntries,
      current: current.fuelEntries,
      idOf: (item) => item.id,
      updatedAtOf: (item) => item.date,
      save: _financeRepository.saveFuelEntry,
      shouldSkip: (item) =>
          (item.tripId != null && conflictingTripIds.contains(item.tripId)) ||
          conflictingDocumentIds.contains(item.documentId),
      counters: counters,
    );
    final currentBudgets = {
      for (final budget in current.budgets) budget.tripId: budget,
    };
    for (final budget in snapshot.budgets) {
      if (conflictingTripIds.contains(budget.tripId)) {
        counters.skipped++;
        counters.conflicts++;
        continue;
      }
      final existingBudget = currentBudgets[budget.tripId];
      if (existingBudget == null) {
        await _financeRepository.saveTripBudget(budget);
        counters.restored++;
        continue;
      }
      counters.skipped++;
      if (_canonical(budget) != _canonical(existingBudget)) {
        counters.conflicts++;
      }
    }
    await _mergeString(
      incoming: snapshot.bookings,
      current: current.bookings,
      idOf: (item) => item.id,
      updatedAtOf: (item) => item.startsAt ?? item.endsAt,
      save: _financeRepository.saveBooking,
      shouldSkip: (item) =>
          conflictingTripIds.contains(item.tripId) ||
          (item.documentId != null &&
              conflictingDocumentIds.contains(item.documentId)),
      counters: counters,
    );
    await _mergeString(
      incoming: snapshot.tracks,
      current: current.tracks,
      idOf: (item) => item.id,
      updatedAtOf: (item) => item.updatedAt ?? item.createdAt,
      save: _travelHistoryService.saveTrack,
      shouldSkip: (item) =>
          item.tripId != null && conflictingTripIds.contains(item.tripId),
      counters: counters,
    );
    await _mergeString(
      incoming: snapshot.memories,
      current: current.memories,
      idOf: (item) => item.id,
      updatedAtOf: (item) => item.updatedAt ?? item.createdAt,
      save: _travelHistoryService.saveMemory,
      shouldSkip: (item) =>
          item.tripId != null && conflictingTripIds.contains(item.tripId),
      counters: counters,
    );
    return counters;
  }

  Future<_RestoreCounters> _saveAll(_BackupSnapshot snapshot) async {
    final counters = _RestoreCounters();
    if (snapshot.reminderSettings != null) {
      await _reminderRepository.saveSettings(snapshot.reminderSettings!);
      counters.restored++;
    }
    if (snapshot.userState != null) {
      await _userStateBackupService.restore(snapshot.userState!);
      counters.restored++;
    }
    if (snapshot.profile != null) {
      await _profileRepository.saveProfile(snapshot.profile!);
      counters.restored++;
    }
    for (final item in snapshot.trips) {
      await _tripRepository.saveTrip(item);
      counters.restored++;
    }
    for (final item in snapshot.checklist) {
      await _checklistRepository.saveItem(item);
      counters.restored++;
    }
    for (final item in snapshot.journal) {
      await _journalRepository.saveEntry(item);
      counters.restored++;
    }
    for (final item in snapshot.maintenance) {
      await _maintenanceRepository.saveRecord(item);
      counters.restored++;
    }
    for (final item in snapshot.documents) {
      await _documentRepository.saveDocument(item);
      counters.restored++;
    }
    for (final item in snapshot.expenses) {
      await _financeRepository.saveExpense(item);
      counters.restored++;
    }
    for (final item in snapshot.fuelEntries) {
      await _financeRepository.saveFuelEntry(item);
      counters.restored++;
    }
    for (final item in snapshot.budgets) {
      await _financeRepository.saveTripBudget(item);
      counters.restored++;
    }
    for (final item in snapshot.bookings) {
      await _financeRepository.saveBooking(item);
      counters.restored++;
    }
    for (final item in snapshot.tracks) {
      await _travelHistoryService.saveTrack(item);
      counters.restored++;
    }
    for (final item in snapshot.memories) {
      await _travelHistoryService.saveMemory(item);
      counters.restored++;
    }
    return counters;
  }

  Future<Set<int>> _mergeInt<T extends Object>({
    required List<T> incoming,
    required List<T> current,
    required int? Function(T item) idOf,
    required Future<Object?> Function(T item) save,
    required _RestoreCounters counters,
  }) async {
    final byId = {
      for (final item in current)
        if (idOf(item) != null) idOf(item)!: item,
    };
    final conflictingIds = <int>{};

    for (final item in incoming) {
      final id = idOf(item);
      final existing = id == null ? null : byId[id];
      if (existing != null) {
        counters.skipped++;
        if (_canonical(item) != _canonical(existing)) {
          // Integer IDs are installation-local auto-increment values, not
          // cross-device identities. Never overwrite a local row solely
          // because an unrelated backup row reused the same integer.
          counters.conflicts++;
          conflictingIds.add(id!);
        }
        continue;
      }
      await save(item);
      counters.restored++;
    }
    return conflictingIds;
  }

  Future<void> _mergeString<T extends Object>({
    required List<T> incoming,
    required List<T> current,
    required String Function(T item) idOf,
    required DateTime? Function(T item) updatedAtOf,
    required Future<Object?> Function(T item) save,
    bool Function(T item)? shouldSkip,
    required _RestoreCounters counters,
  }) async {
    final byId = {for (final item in current) idOf(item): item};
    for (final item in incoming) {
      if (shouldSkip?.call(item) == true) {
        counters.skipped++;
        counters.conflicts++;
        continue;
      }
      final existing = byId[idOf(item)];
      if (existing != null &&
          !_isIncomingNewer(updatedAtOf(item), updatedAtOf(existing))) {
        counters.skipped++;
        if (_canonical(item) != _canonical(existing)) counters.conflicts++;
        continue;
      }
      await save(item);
      counters.restored++;
    }
  }

  Future<void> _cleanupUnreferencedMaterializedFiles(
    _MaterializedRestore materialized,
  ) async {
    if (materialized.copiedPaths.isEmpty) return;
    final current = await _loadSnapshot();
    final referenced = _collectFilePaths(current).toSet();
    final orphaned = materialized.copiedPaths
        .where((path) => !referenced.contains(path))
        .toList(growable: false);
    if (orphaned.isEmpty) return;
    await _fileStorageService.deleteFiles(orphaned);
    materialized.copiedPaths.removeWhere(orphaned.contains);
  }

  bool _isIncomingNewer(DateTime? incoming, DateTime? existing) {
    if (existing == null) return true;
    if (incoming == null) return false;
    return incoming.isAfter(existing);
  }

  Iterable<String> _collectFilePaths(_BackupSnapshot snapshot) sync* {
    for (final document in snapshot.documents) {
      yield* document.filePaths;
    }
    for (final maintenance in snapshot.maintenance) {
      yield* maintenance.attachmentPaths;
    }
    for (final track in snapshot.tracks) {
      if (track.localFilePath != null && track.localFilePath!.isNotEmpty) {
        yield track.localFilePath!;
      }
    }
    for (final memory in snapshot.memories) {
      yield* memory.localPhotoPaths;
    }
  }

  String _backupPathForFile(String filePath) {
    final name = p.basename(filePath);
    final directory =
        filePath.toLowerCase().contains('thumb') ? 'thumbnails' : 'documents';
    final digest =
        sha256.convert(utf8.encode(filePath)).toString().substring(0, 16);
    return 'files/$directory/${digest}_${_safeFileName(name)}';
  }

  void _checkCreateEntryBounds(
    int bytes,
    int expandedSoFar,
    String path, {
    bool structured = false,
  }) {
    final limit =
        structured ? maxStructuredPayloadBytes : maxArchiveEntryBytes;
    if (bytes < 0 || bytes > limit) {
      throw StateError('Backup entry exceeds safe limit: $path');
    }
    if (expandedSoFar + bytes > maxExpandedArchiveBytes) {
      throw StateError('Backup expanded size exceeds the safe limit');
    }
  }

  Future<BackupManifestFile> _manifestFileFromDisk(
    File file,
    String archivePath, {
    String? sourcePath,
  }) async {
    final digest = await sha256.bind(file.openRead()).first;
    return BackupManifestFile(
      path: archivePath,
      sha256: digest.toString(),
      size: await file.length(),
      sourcePath: sourcePath,
    );
  }

  void _validateArchiveBounds(Archive archive) {
    if (archive.files.length > maxArchiveEntries) {
      throw const FormatException('Backup contains too many archive entries');
    }
    var expandedBytes = 0;
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final size = file.size;
      if (size < 0 || size > maxArchiveEntryBytes) {
        throw const FormatException(
          'Backup entry exceeds the safe extraction limit',
        );
      }
      expandedBytes += size;
      if (expandedBytes > maxExpandedArchiveBytes) {
        throw const FormatException(
          'Backup expanded size exceeds the safe extraction limit',
        );
      }
    }
  }

  String _sha256ArchiveFile(ArchiveFile file) {
    final stream = file.getContent();
    if (stream == null) {
      throw const FormatException('Archive entry has no readable content');
    }
    final output = _DigestCollector();
    final input = sha256.startChunkedConversion(output);
    try {
      while (!stream.isEOS) {
        final remaining = stream.length;
        if (remaining <= 0) break;
        final count = remaining > 64 * 1024 ? 64 * 1024 : remaining;
        input.add(stream.readBytes(count).toUint8List());
      }
      input.close();
      final digest = output.value;
      if (digest == null) {
        throw const FormatException('Archive entry hash could not be computed');
      }
      return digest.toString();
    } finally {
      stream.closeSync();
    }
  }

  Object? _decodeStructuredArchiveFile(ArchiveFile file, String path) {
    if (file.size < 0 || file.size > maxStructuredPayloadBytes) {
      throw FormatException(
        'Structured backup payload exceeds safe limit: $path',
      );
    }
    final bytes = file.readBytes();
    if (bytes == null) {
      throw FormatException('Structured backup payload is unreadable: $path');
    }
    return jsonDecode(utf8.decode(bytes));
  }

  String _prettyJson(Object? value) {
    return const JsonEncoder.withIndent('  ').convert(value);
  }

  String _canonical(Object value) {
    if (value is VehicleProfile) return jsonEncode(value.toMap());
    if (value is TripPlan) return jsonEncode(value.toMap());
    if (value is CamperChecklistItem) return jsonEncode(value.toMap());
    if (value is JournalEntry) return jsonEncode(value.toMap());
    if (value is MaintenanceRecord) return jsonEncode(value.toMap());
    if (value is VehicleDocument) return jsonEncode(value.toMap());
    if (value is Expense) return jsonEncode(value.toMap());
    if (value is FuelEntry) return jsonEncode(value.toMap());
    if (value is TripBudget) return jsonEncode(value.toMap());
    if (value is TripBooking) return jsonEncode(value.toMap());
    if (value is GpxTrack) return jsonEncode(value.toMap());
    if (value is TravelMemory) return jsonEncode(value.toMap());
    return value.toString();
  }

  Future<Directory> _defaultDirectory() async {
    return getTemporaryDirectory();
  }

  Future<File> _writeExport({
    required Directory? outputDirectory,
    required String fileName,
    required List<int> bytes,
  }) async {
    final directory = outputDirectory ?? await _defaultDirectory();
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, fileName));
    return file.writeAsBytes(bytes, flush: true);
  }

  Future<File> _uniqueFile(Directory directory, String fileName) async {
    final base = p.basenameWithoutExtension(fileName);
    final extension = p.extension(fileName);
    var candidate = File(p.join(directory.path, fileName));
    var suffix = 1;
    while (await candidate.exists()) {
      candidate = File(p.join(directory.path, '$base-$suffix$extension'));
      suffix++;
    }
    return candidate;
  }

  pw.Widget _pdfTable(List<String> headers, List<List<String>> rows) {
    if (rows.isEmpty) return pw.Text('No records.');
    return pw.TableHelper.fromTextArray(headers: headers, data: rows);
  }

  String _csv(List<List<Object?>> rows) {
    return rows.map((row) => row.map(_csvCell).join(',')).join('\n');
  }

  String _csvCell(Object? value) {
    final text = (value ?? '').toString();
    final escaped = text.replaceAll('"', '""');
    return '"$escaped"';
  }

  String _dateStamp(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }

  String _date(DateTime date) => _dateStamp(date);

  String _optionalDate(DateTime? date) => date == null ? '' : _date(date);

  String _safeFileName(String input) {
    return input.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  }
}

class _MaterializedRestore {
  const _MaterializedRestore({
    required this.snapshot,
    required this.copiedPaths,
  });

  final _BackupSnapshot snapshot;
  final List<String> copiedPaths;
}

class _BackupSnapshot {
  const _BackupSnapshot({
    required this.profile,
    this.reminderSettings,
    this.userState,
    required this.trips,
    required this.checklist,
    required this.journal,
    required this.maintenance,
    required this.documents,
    required this.expenses,
    required this.fuelEntries,
    required this.budgets,
    required this.bookings,
    required this.tracks,
    required this.memories,
  });

  final VehicleProfile? profile;
  final ReminderSettings? reminderSettings;
  final Map<String, String>? userState;
  final List<TripPlan> trips;
  final List<CamperChecklistItem> checklist;
  final List<JournalEntry> journal;
  final List<MaintenanceRecord> maintenance;
  final List<VehicleDocument> documents;
  final List<Expense> expenses;
  final List<FuelEntry> fuelEntries;
  final List<TripBudget> budgets;
  final List<TripBooking> bookings;
  final List<GpxTrack> tracks;
  final List<TravelMemory> memories;

  int get recordCount {
    return (profile == null ? 0 : 1) +
        (reminderSettings == null && userState == null ? 0 : 1) +
        trips.length +
        checklist.length +
        journal.length +
        maintenance.length +
        documents.length +
        expenses.length +
        fuelEntries.length +
        budgets.length +
        bookings.length +
        tracks.length +
        memories.length;
  }
}

class _RestoreCounters {
  var restored = 0;
  var skipped = 0;
  var conflicts = 0;
}

class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

const _dataPaths = [
  'data/vehicles.json',
  'data/trips.json',
  'data/checklist.json',
  'data/journal.json',
  'data/maintenance.json',
  'data/documents.json',
  'data/expenses.json',
  'data/fuel.json',
  'data/budgets.json',
  'data/bookings.json',
  'data/gpx_tracks.json',
  'data/travel_memories.json',
  'data/settings.json',
];
