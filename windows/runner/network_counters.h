#pragma once
#include <array>
#include <cstdint>
#include <optional>
#include <string>

std::optional<std::array<int64_t, 3>> PlaybackNetworkCounters(const std::string& peer);
