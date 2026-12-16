// File-input harness for common::DBConfigManager::loadJsonStr (common/dbconfig.h): the per-dataset
// replication config JSON. Input: first line = db name to query, the rest = the JSON document.
// AFL target: argv[1] is the input file.
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>

#include "common/dbconfig.h"
#include "common/segment_utils.h"

int main(int argc, char** argv) {
  if (argc < 2) {
    std::cerr << "usage: " << argv[0] << " <input>" << std::endl;
    return 2;
  }
  std::ifstream f(argv[1], std::ios::binary);
  std::stringstream ss;
  ss << f.rdbuf();
  const std::string data = ss.str();
  const auto nl = data.find('\n');
  const std::string db = data.substr(0, nl);
  const std::string json = nl == std::string::npos ? std::string() : data.substr(nl + 1);

  auto* mgr = common::DBConfigManager::get();
  const bool ok = mgr->loadJsonStr(json);
  std::cout << "loaded " << ok << " valid " << mgr->hasValidData() << std::endl;
  std::cout << "segment " << common::DbNameToSegment(db) << std::endl;
  std::cout << "shard " << common::ExtractShardId(db) << std::endl;
  std::cout << "partition " << common::DbNameToHelixPartitionName(db) << std::endl;
  std::cout << "mode " << mgr->getReplicationMode(db, 7) << std::endl;
  return 0;
}
