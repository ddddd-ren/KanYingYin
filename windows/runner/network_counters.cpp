#include "network_counters.h"
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <netioapi.h>

// 只查实际下载端点对应的路由。排除本机回环，避免把播放器中转流量算两次。
std::optional<std::array<int64_t, 3>> PlaybackNetworkCounters(const std::string& peer) {
  SOCKADDR_INET address{};
  if (::InetPtonA(AF_INET, peer.c_str(), &address.Ipv4.sin_addr) == 1) {
    address.si_family = AF_INET;
  } else if (::InetPtonA(AF_INET6, peer.c_str(), &address.Ipv6.sin6_addr) == 1) {
    address.si_family = AF_INET6;
  } else {
    return std::nullopt;
  }
  ULONG index = 0;
  if (::GetBestInterfaceEx(reinterpret_cast<sockaddr*>(&address), &index) != NO_ERROR) {
    return std::nullopt;
  }
  MIB_IF_ROW2 row{};
  row.InterfaceIndex = index;
  if (::GetIfEntry2(&row) != NO_ERROR || row.OperStatus != IfOperStatusUp ||
      row.Type == IF_TYPE_SOFTWARE_LOOPBACK) return std::nullopt;
  return std::array<int64_t, 3>{static_cast<int64_t>(row.InterfaceLuid.Value),
                                static_cast<int64_t>(row.InOctets),
                                static_cast<int64_t>(row.OutOctets)};
}
