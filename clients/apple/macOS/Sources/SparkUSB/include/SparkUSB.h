#pragma once
#include <stdint.h>

// A single attached Samsung phone. A location identifies the physical port across AOA enumeration.
typedef struct { uint64_t entry; uint32_t location; int accessory; } SparkPhone;
typedef struct SparkPipe SparkPipe;
int spark_find_phone(SparkPhone *phone);
int spark_switch_phone(SparkPhone phone);
SparkPipe *spark_open_phone(SparkPhone phone);
int spark_read_phone(SparkPipe *pipe, uint8_t *bytes, uint32_t capacity, uint32_t timeout);
int spark_write_phone(SparkPipe *pipe, const uint8_t *bytes, uint32_t count);
void spark_close_phone(SparkPipe *pipe);
