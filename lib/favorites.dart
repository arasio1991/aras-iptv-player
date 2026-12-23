import 'db.dart';

/// Favorites (v3.0) — the heart on cards + the Favorites tab.
///
/// A favorite is a snapshot of the item (name/cover/rating/url) so
/// the Favorites grid renders without re-querying the catalog.
/// `kind` is 'movie' or 'series'; live channels cannot be favorited
/// (the prototype's favorites are movies/series only).
class FavoriteItem {
  final String kind;
  final String itemId;
  final String name;
  final String cover;
  final double rating;
  final int added;
  final String url;
  final String categoryId;
  final int addedAtMs;

  const FavoriteItem({
    required this.kind,
    required this.itemId,
    required this.name,
    required this.cover,
    this.rating = 0,
    this.added = 0,
    required this.url,
    this.categoryId = '',
    required this.addedAtMs,
  });

  bool get isSeries => kind == 'series';

  Map<String, Object?> toRow() => {
        'kind': kind,
        'item_id': itemId,
        'name': name,
        'cover': cover,
        'rating': rating,
        'added': added,
        'url': url,
        'category_id': categoryId,
        'added_at': addedAtMs,
      };

  factory FavoriteItem.fromRow(Map<String, Object?> r) => FavoriteItem(
        kind: r['kind'].toString(),
        itemId: r['item_id'].toString(),
        name: r['name'].toString(),
        cover: r['cover']?.toString() ?? '',
        rating: (r['rating'] as num?)?.toDouble() ?? 0,
        added: (r['added'] as num?)?.toInt() ?? 0,
        url: r['url']?.toString() ?? '',
        categoryId: r['category_id']?.toString() ?? '',
        addedAtMs: (r['added_at'] as num?)?.toInt() ?? 0,
      );
}

/// The favorites store both data paths share. Xtream accounts use
/// the SQLite table (survives restarts); M3U accounts have no
/// catalog DB, so they use the in-memory implementation (session
/// only — noted in the v3.0 report).
abstract class FavoritesRepository {
  Future<bool> isFavorite(String kind, String itemId);

  /// Toggles the item; returns true when it is a favorite now.
  Future<bool> toggle(FavoriteItem item);

  /// Most-recently-favorited first.
  Future<List<FavoriteItem>> list();
}

/// SQLite-backed favorites (Xtream path).
class DbFavorites implements FavoritesRepository {
  final AppDatabase db;

  DbFavorites(this.db);

  @override
  Future<bool> isFavorite(String kind, String itemId) =>
      db.isFavorite(kind, itemId);

  @override
  Future<bool> toggle(FavoriteItem item) => db.toggleFavorite(item);

  @override
  Future<List<FavoriteItem>> list() => db.favoriteList();
}

/// In-memory favorites (M3U path — session only).
class MemoryFavorites implements FavoritesRepository {
  final _items = <String, FavoriteItem>{};

  String _key(String kind, String itemId) => '$kind|$itemId';

  @override
  Future<bool> isFavorite(String kind, String itemId) async =>
      _items.containsKey(_key(kind, itemId));

  @override
  Future<bool> toggle(FavoriteItem item) async {
    final key = _key(item.kind, item.itemId);
    if (_items.containsKey(key)) {
      _items.remove(key);
      return false;
    }
    _items[key] = item;
    return true;
  }

  @override
  Future<List<FavoriteItem>> list() async {
    final items = _items.values.toList()
      ..sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
    return items;
  }
}
