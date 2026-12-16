// File-input harness for the rocksdb_admin thrift blob decoders: what AdminHandler does with bytes it
// reads from outside the process.
//   - admin::DecodeThriftStruct<DBMetaData> (rocksdb_admin/utils.h, Compact protocol): the DB meta
//     blob read back from a backup / S3 dbmeta file (admin_handler.cpp: restoreDB, addS3SstFilesToDB).
//   - KafkaMessagePayload, Binary protocol: every Kafka message payload ingested by
//     startMessageIngestion. admin_handler.cpp's DeserializeKafkaPayload / DecodeThriftStruct(void*,
//     size_t, T*) live in an anonymous namespace (not linkable), so this repeats their one call,
//     apache::thrift::BinarySerializer::deserialize, verbatim.
// Each decoded struct is re-encoded (admin::EncodeThriftStruct) and its fields printed.
// AFL target: argv[1] is the input file.
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>

#include "glog/logging.h"
#include "rocksdb_admin/gen-cpp2/rocksdb_admin_types.h"
#include "rocksdb_admin/utils.h"
#include "thrift/lib/cpp2/protocol/Serializer.h"

int main(int argc, char** argv) {
  if (argc < 2) {
    std::cerr << "usage: " << argv[0] << " <input>" << std::endl;
    return 2;
  }
  std::ifstream f(argv[1], std::ios::binary);
  std::stringstream ss;
  ss << f.rdbuf();
  const std::string data = ss.str();

  admin::DBMetaData meta;
  if (admin::DecodeThriftStruct(data, &meta)) {
    std::cout << "meta db_name=" << meta.db_name;
    if (meta.__isset.s3_bucket) std::cout << " s3_bucket=" << meta.s3_bucket;
    if (meta.__isset.s3_path) std::cout << " s3_path=" << meta.s3_path;
    if (meta.__isset.last_kafka_msg_timestamp_ms)
      std::cout << " last_kafka_msg_timestamp_ms=" << meta.last_kafka_msg_timestamp_ms;
    std::cout << std::endl;
    std::string out;
    const bool encoded = admin::EncodeThriftStruct(meta, &out);
    std::cout << "meta re-encoded " << encoded << " " << out.size() << std::endl;
  } else {
    std::cout << "meta decode failed" << std::endl;
  }

  admin::KafkaMessagePayload payload;
  try {
    apache::thrift::BinarySerializer::deserialize(folly::StringPiece(data.data(), data.size()),
                                                  payload);
    std::cout << "payload op_code=" << static_cast<int>(payload.op_code);
    if (payload.__isset.value) std::cout << " value=" << payload.value;
    std::cout << std::endl;
    std::string out;
    const bool encoded = admin::EncodeThriftStruct(payload, &out);
    std::cout << "payload re-encoded " << encoded << " " << out.size() << std::endl;
  } catch (const std::exception& ex) {
    std::cout << "payload decode failed: " << ex.what() << std::endl;
  }
  return 0;
}
