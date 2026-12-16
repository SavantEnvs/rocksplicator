// File-input harness for the follower's replication apply path (rocksdb_replicator): the
// ReplicateResponse an upstream peer sends back to ReplicatedDB::pullFromUpstream
// (replicated_db.cpp), decoded with the Compact protocol, then for every Update exactly what
// pullFromUpstream does: coalesce raw_data and hand it to RocksDbWrapper::HandleReplicateResponse,
// which builds a rocksdb::WriteBatch from the peer's bytes and writes it to the local DB. Each update's
// batch is also iterated with replicator::LogExtractor (the leader-side timestamp extractor).
// The DB is fresh per input: a new directory under $TMPDIR (mkdtemp), destroyed before exit, so no
// state survives between inputs. AFL target: argv[1] is the input file.
#include <stdlib.h>
#include <unistd.h>

#include <fstream>
#include <iostream>
#include <memory>
#include <sstream>
#include <string>

#include "rocksdb/db.h"
#include "rocksdb/options.h"
#include "rocksdb/write_batch.h"
#include "rocksdb_replicator/rocksdb_replicator.h"
#include "rocksdb_replicator/rocksdb_wrapper.h"
#include "rocksdb_replicator/thrift/gen-cpp2/replicator_types.h"
#include "thrift/lib/cpp2/protocol/Serializer.h"

namespace {
struct Counter : public rocksdb::WriteBatch::Handler {
  void Put(const rocksdb::Slice&, const rocksdb::Slice&) override { ++puts; }
  void Delete(const rocksdb::Slice&) override { ++deletes; }
  void Merge(const rocksdb::Slice&, const rocksdb::Slice&) override { ++merges; }
  int puts = 0, deletes = 0, merges = 0;
};
}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    std::cerr << "usage: " << argv[0] << " <input>" << std::endl;
    return 2;
  }
  std::ifstream f(argv[1], std::ios::binary);
  std::stringstream ss;
  ss << f.rdbuf();
  const std::string data = ss.str();

  replicator::ReplicateResponse response;
  try {
    apache::thrift::CompactSerializer::deserialize(folly::StringPiece(data.data(), data.size()),
                                                   response);
  } catch (const std::exception& ex) {
    std::cout << "decode failed: " << ex.what() << std::endl;
    return 0;
  }
  std::cout << "updates " << response.updates.size() << std::endl;

  const char* tmp = getenv("TMPDIR");
  std::string dir = std::string(tmp && *tmp ? tmp : "/tmp") + "/replicator_apply.XXXXXX";
  if (mkdtemp(&dir[0]) == nullptr) {
    perror("mkdtemp");
    return 1;
  }
  const std::string db_path = dir + "/db";
  rocksdb::Options options;
  options.create_if_missing = true;
  rocksdb::DB* raw_db = nullptr;
  auto s = rocksdb::DB::Open(options, db_path, &raw_db);
  if (!s.ok()) {
    std::cerr << "open " << db_path << ": " << s.ToString() << std::endl;
    rmdir(dir.c_str());
    return 1;
  }
  {
    std::shared_ptr<rocksdb::DB> db(raw_db);
    auto wrapper = std::make_shared<replicator::RocksDbWrapper>("fuzz_db", db);
    for (auto& update : response.updates) {
      auto range = update.raw_data.coalesce();
      std::string raw(reinterpret_cast<const char*>(range.data()), range.size());
      rocksdb::WriteBatch batch(raw);
      replicator::LogExtractor extractor;
      extractor.ms = 0;
      Counter counter;
      auto it = batch.Iterate(&extractor);
      auto ic = batch.Iterate(&counter);
      std::cout << "update seq " << update.seq_no << " ts " << update.timestamp << " bytes "
                << raw.size() << " extract " << it.ok() << " ms " << extractor.ms << " puts "
                << counter.puts << " deletes " << counter.deletes << " merges " << counter.merges
                << " iterate " << ic.ok() << std::endl;
      const bool applied = wrapper->HandleReplicateResponse(&update);
      std::cout << "applied " << applied << " latest " << wrapper->LatestSequenceNumber()
                << std::endl;
      if (!applied) break;  // pullFromUpstream stops at the first failed update
    }
    if (response.__isset.role) std::cout << "role " << static_cast<int>(response.role) << std::endl;
  }
  rocksdb::DestroyDB(db_path, options);
  rmdir(db_path.c_str());
  rmdir(dir.c_str());
  return 0;
}
