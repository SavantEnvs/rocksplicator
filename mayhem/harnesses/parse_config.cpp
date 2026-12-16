// File-input harness for common::parseConfig (common/thrift_router.h): the JSON shard map a
// ThriftRouter reads from its config file. Walks the parsed layout the way
// common/tests/parse_config_test.cpp does, so stale host pointers (a4eaa65) are dereferenced.
// AFL target: argv[1] is the input file.
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>

#include "common/thrift_router.h"

int main(int argc, char** argv) {
  if (argc < 2) {
    std::cerr << "usage: " << argv[0] << " <shard-map.json> [local_group]" << std::endl;
    return 2;
  }
  std::ifstream f(argv[1], std::ios::binary);
  std::stringstream ss;
  ss << f.rdbuf();
  const std::string local_group = argc > 2 ? argv[2] : "us-east-1a_pg1";

  auto layout = common::parseConfig(ss.str(), local_group);
  if (!layout) {
    std::cout << "invalid" << std::endl;
    return 0;
  }
  std::cout << "segments " << layout->segments.size() << std::endl;
  for (const auto& segment : layout->segments) {
    std::cout << "segment " << segment.first << std::endl;
    for (size_t shard = 0; shard < segment.second.shard_to_hosts.size(); ++shard) {
      for (const auto& host : segment.second.shard_to_hosts[shard]) {
        std::cout << "  shard " << shard << " " << host.first->addr.describe() << " role "
                  << static_cast<int>(host.second) << " groups " << host.first->groups_prefix_lengths.size()
                  << std::endl;
      }
    }
  }
  std::cout << "hosts " << layout->all_hosts.size() << std::endl;
  return 0;
}
