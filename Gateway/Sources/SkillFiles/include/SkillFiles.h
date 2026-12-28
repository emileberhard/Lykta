#pragma once

#include <stddef.h>

struct EmbeddedSkillFile {
    const char *_Nonnull path;
    const unsigned char *_Nonnull bytes;
    size_t count;
};

const struct EmbeddedSkillFile *_Nonnull embeddedSkillFiles(void);
extern const size_t embeddedSkillFileCount;
