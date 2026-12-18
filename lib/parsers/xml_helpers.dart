/// Shared lightweight XML / Iterable helpers used across OOXML parsers.
library;

extension IterableFirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
