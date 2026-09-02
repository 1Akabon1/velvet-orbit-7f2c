// Backfills C++20 library pieces that libstdc++ 10 (Debian Bullseye, the
// shipping-build chroot) lacks. Force-included game-wide from the root
// CMakeLists; every definition is guarded so newer toolchains no-op it.
#pragma once

#include <memory>
#include <type_traits>
#include <utility>

#if !defined(__cpp_lib_bit_cast)
#include <bit>
namespace std {
template <typename To, typename From>
  requires(sizeof(To) == sizeof(From) && std::is_trivially_copyable_v<To> &&
           std::is_trivially_copyable_v<From>)
constexpr To bit_cast(const From& from) noexcept {
  return __builtin_bit_cast(To, from);
}
}  // namespace std
#endif

// libstdc++ 10 predates make_unique_for_overwrite (C++20).
#if !defined(__cpp_lib_smart_ptr_for_overwrite)
namespace std {
template <typename T>
  requires std::is_unbounded_array_v<T>
constexpr unique_ptr<T> make_unique_for_overwrite(size_t n) {
  return unique_ptr<T>(new std::remove_extent_t<T>[n]);
}
}  // namespace std
#endif
