import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../model/drink_model.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;
  const ApiException(this.message, {this.statusCode});
  @override
  String toString() => message;
}

/// Hanya menggunakan endpoint publik TheCocktailDB v1.
class DrinkApiService {
  static const String baseUrl = 'https://www.thecocktaildb.com/api/json/v1/1';
  static const Duration requestTimeout = Duration(seconds: 12);
  final http.Client _client;
  final Map<String, DrinkDetail> _details = {};
  List<DrinkSummary>? _catalog;
  Future<List<DrinkSummary>>? _catalogRequest;
  bool _disposed = false;

  DrinkApiService({http.Client? client}) : _client = client ?? http.Client();

  void _ensureActive() {
    if (_disposed) throw const ApiException('Layanan minuman sudah ditutup.');
  }

  Future<List<Map<String, dynamic>>> _request(
    String endpoint, [
    Map<String, String> parameters = const {},
  ]) async {
    _ensureActive();
    final uri = Uri.parse('$baseUrl/$endpoint')
        .replace(queryParameters: parameters.isEmpty ? null : parameters);
    try {
      final response = await _client
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(requestTimeout);
      _ensureActive();
      if (response.statusCode != 200) {
        throw ApiException(
          'Gagal memuat minuman. Server mengembalikan kode ${response.statusCode}.',
          statusCode: response.statusCode,
        );
      }
      if (response.body.trim().isEmpty) return [];
      final dynamic decoded = jsonDecode(response.body);
      if (decoded == null) return [];
      if (decoded is! Map<String, dynamic>) {
        throw const ApiException('Format data dari server tidak valid.');
      }
      final dynamic rows = decoded['drinks'];
      if (rows == null) return [];
      if (rows is! List) {
        throw const ApiException(
          'Format daftar minuman dari server tidak valid.',
        );
      }
      return rows.whereType<Map<String, dynamic>>().toList();
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException(
        'Permintaan melebihi batas waktu (timeout). Silakan coba lagi.',
      );
    } on SocketException {
      throw const ApiException(
        'Koneksi internet bermasalah. Periksa jaringan Anda.',
      );
    } on http.ClientException {
      throw const ApiException(
        'Tidak dapat menghubungi server. Silakan coba lagi.',
      );
    } on FormatException {
      throw const ApiException('Gagal membaca data JSON dari server.');
    } catch (_) {
      throw const ApiException(
        'Terjadi kendala saat memuat minuman. Silakan coba lagi.',
      );
    }
  }

  List<DrinkSummary> _summaries(Iterable<Map<String, dynamic>> rows) {
    final unique = <String, DrinkSummary>{};
    for (final row in rows) {
      final drink = DrinkSummary.fromJson(row);
      if (drink.id.isNotEmpty) unique[drink.id] = drink;
    }
    return List.unmodifiable(unique.values);
  }

  Future<List<DrinkSummary>> getNonAlcoholicDrinks() async {
    _ensureActive();
    if (_catalog != null) return _catalog!;
    if (_catalogRequest != null) return _catalogRequest!;
    final request = _loadCatalog();
    _catalogRequest = request;
    try {
      return await request;
    } finally {
      _catalogRequest = null;
    }
  }

  Future<List<DrinkSummary>> _loadCatalog() async {
    final rows = await _request('filter.php', {'a': 'Non_Alcoholic'});
    final catalog = _summaries(rows);
    // Jangan menyimpan hasil kosong agar permintaan berikutnya dapat mencoba lagi.
    if (catalog.isNotEmpty) _catalog = catalog;
    return catalog;
  }

  Future<DrinkDetail> getDrinkDetail(String id) async {
    _ensureActive();
    final cleanId = id.trim();
    if (cleanId.isEmpty) {
      throw const ApiException('ID minuman tidak boleh kosong.');
    }
    final cached = _details[cleanId];
    if (cached != null) return cached;
    final rows = await _request('lookup.php', {'i': cleanId});
    if (rows.isEmpty) {
      throw const ApiException('Minuman tidak ditemukan di server.');
    }
    final detail = DrinkDetail.fromJson(rows.first);
    if (detail.id != cleanId) {
      throw const ApiException('ID detail minuman dari server tidak sesuai.');
    }
    if (!detail.isNonAlcoholic) {
      throw const ApiException(
        'Minuman ini tidak terverifikasi sebagai minuman nonalkohol.',
      );
    }
    _details[detail.id] = detail;
    return detail;
  }

  Future<List<DrinkSummary>> searchDrinks(String query) async {
    _ensureActive();
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return getNonAlcoholicDrinks();
    final rows = await _request('search.php', {'s': cleanQuery});
    final results = <String, DrinkSummary>{};
    for (final row in rows) {
      final detail = DrinkDetail.fromJson(row);
      if (detail.id.isNotEmpty && detail.isNonAlcoholic) {
        _details[detail.id] = detail;
        results[detail.id] = detail.toSummary();
      }
    }
    return List.unmodifiable(results.values);
  }

  Future<List<String>> getCategories() async {
    final rows = await _request('list.php', {'c': 'list'});
    final categories = <String>{};
    for (final row in rows) {
      final value = row['strCategory'];
      if (value is String &&
          value.trim().isNotEmpty &&
          value.trim().toLowerCase() != 'null') {
        categories.add(value.trim());
      }
    }
    final sorted = categories.toList()..sort();
    return List.unmodifiable(sorted);
  }

  Future<List<DrinkSummary>> getDrinksByCategory(String category) async {
    _ensureActive();
    final cleanCategory = category.trim();
    if (cleanCategory.isEmpty) return getNonAlcoholicDrinks();
    final catalog = await getNonAlcoholicDrinks();
    final allowedIds = catalog.map((drink) => drink.id).toSet();
    final rows = await _request('filter.php', {'c': cleanCategory});
    // Filter kategori tidak memuat strAlcoholic: cocokkan ID katalog nonalkohol.
    return List.unmodifiable(
      _summaries(rows).where((drink) => allowedIds.contains(drink.id)),
    );
  }

  Future<DrinkDetail> getRandomNonAlcoholicDrink() async {
    _ensureActive();
    ApiException? lastError;
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        final rows = await _request('random.php');
        if (rows.isEmpty) continue;
        final detail = DrinkDetail.fromJson(rows.first);
        if (detail.id.isNotEmpty && detail.isNonAlcoholic) {
          _details[detail.id] = detail;
          return detail;
        }
      } on ApiException catch (error) {
        _ensureActive();
        lastError = error;
        // Gangguan jaringan langsung menuju fallback, bukan lima timeout.
        break;
      }
    }
    final catalog = (await getNonAlcoholicDrinks()).toList()..shuffle();
    for (final summary in catalog) {
      try {
        return await getDrinkDetail(summary.id);
      } on ApiException catch (error) {
        _ensureActive();
        lastError = error;
        // Hanya data hilang/tidak aman yang dilanjutkan ke ID berikutnya.
        // Hindari mengulang timeout untuk setiap item katalog.
        if (error.statusCode != null ||
            (!error.message.contains('tidak ditemukan') &&
                !error.message.contains('tidak terverifikasi') &&
                !error.message.contains('tidak sesuai'))) {
          rethrow;
        }
      }
    }
    throw lastError ??
        const ApiException(
          'Minuman nonalkohol belum tersedia. Silakan coba lagi.',
        );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _client.close();
    _details.clear();
    _catalog = null;
    _catalogRequest = null;
  }
}
