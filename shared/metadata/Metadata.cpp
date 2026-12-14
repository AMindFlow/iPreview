#include "IPreviewMetadata.h"

#include <algorithm>
#include <array>
#include <cstring>
#include <limits>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace {
using Bytes = std::vector<uint8_t>;
using Values = std::array<std::string, 2>;
constexpr uint64_t metadataLimit = 64 * 1024 * 1024;
enum class Failure { unsupported = 1, text, io };

void require(bool valid) {
    if (!valid) throw Failure::unsupported;
}

uint32_t integer(const uint8_t *bytes, bool little = false, int size = 4) {
    uint32_t value = 0;
    for (int index = 0; index < size; ++index)
        value = (value << 8) | bytes[little ? size - index - 1 : index];
    return value;
}

void appendInteger(Bytes &bytes, uint32_t value, bool little = false, int size = 4) {
    for (int index = 0; index < size; ++index)
        bytes.push_back(static_cast<uint8_t>(value >> (8 * (little ? index : size - index - 1))));
}

void append(Bytes &bytes, std::string_view text) {
    bytes.insert(bytes.end(), text.begin(), text.end());
}

void append(Bytes &bytes, const Bytes &data) {
    bytes.insert(bytes.end(), data.begin(), data.end());
}

std::string code(const uint8_t *bytes) {
    return std::string(reinterpret_cast<const char *>(bytes), 4);
}

bool isUTF8(std::string_view text) {
    for (size_t index = 0; index < text.size();) {
        const auto first = static_cast<uint8_t>(text[index++]);
        if (first == 0) return false;
        if (first < 0x80) continue;
        int count = first >= 0xf0 ? 3 : first >= 0xe0 ? 2 : 1;
        if (first < 0xc2 || first > 0xf4 || index + count > text.size()) return false;
        const auto second = static_cast<uint8_t>(text[index]);
        if ((first == 0xe0 && second < 0xa0) || (first == 0xed && second >= 0xa0) ||
            (first == 0xf0 && second < 0x90) || (first == 0xf4 && second >= 0x90)) return false;
        while (count-- > 0)
            if ((static_cast<uint8_t>(text[index++]) & 0xc0) != 0x80) return false;
    }
    return true;
}

struct Reader {
    IPMetadataRead call;
    void *context;

    void read(uint64_t offset, Bytes &bytes) const {
        if (!bytes.empty() && call(context, offset, bytes.data(), bytes.size()) != 0) throw Failure::io;
    }

    Bytes bytes(uint64_t offset, uint64_t size) const {
        require(size <= metadataLimit);
        Bytes result(static_cast<size_t>(size));
        read(offset, result);
        return result;
    }
};

struct Writer {
    IPMetadataWrite call;
    void *context;

    void bytes(const Bytes &data) const {
        if (!data.empty() && call(context, data.data(), data.size()) != 0) throw Failure::io;
    }

    void copy(const Reader &source, uint64_t offset, uint64_t length) const {
        if (length == 0) return;
        Bytes buffer(static_cast<size_t>(std::min<uint64_t>(length, 1024 * 1024)));
        while (length > 0) {
            buffer.resize(static_cast<size_t>(std::min<uint64_t>(length, buffer.size())));
            source.read(offset, buffer);
            bytes(buffer);
            offset += buffer.size();
            length -= buffer.size();
        }
    }
};

struct Slice {
    std::string kind;
    uint64_t offset;
    uint64_t length;
    unsigned header;
    uint64_t body() const { return offset + header; }
    uint64_t bodySize() const { return length - header; }
};

struct Format {
    Values values;
    virtual ~Format() = default;
    virtual void render(const Values &newValues, bool canonical, const Reader &input, const Writer &output) const = 0;
};

struct Flac final : Format {
    std::vector<Slice> blocks;
    Bytes vendor;
    std::vector<Bytes> comments;
    std::array<bool, 2> present{};
    uint64_t audio;
    uint64_t size;

    explicit Flac(const Reader &input, uint64_t length) : size(length) {
        require(size >= 42 && code(input.bytes(0, 4).data()) == "fLaC");
        uint64_t offset = 4;
        bool last = false;
        bool tags = false;
        while (!last) {
            require(offset + 4 <= size && blocks.size() < 8192);
            const auto header = input.bytes(offset, 4);
            const auto kind = static_cast<uint8_t>(header[0] & 0x7f);
            const uint64_t length = integer(header.data() + 1, false, 3);
            require(kind < 127 && size - offset - 4 >= length);
            require(offset == 4 ? kind == 0 && length == 34 : kind != 0);
            blocks.push_back({std::string(1, static_cast<char>(kind)), offset, length + 4, 4});
            if (kind == 4) {
                require(!tags);
                tags = true;
                readComments(input.bytes(offset + 4, length));
            }
            offset += 4 + length;
            last = (header[0] & 0x80) != 0;
        }
        require(size - offset >= 2);
        const auto sync = input.bytes(offset, 2);
        require(sync[0] == 0xff && (sync[1] & 0xfe) == 0xf8);
        audio = offset;
    }

    void readComments(const Bytes &body) {
        size_t offset = 0;
        auto count = [&]() {
            require(body.size() - offset >= 4);
            const auto value = integer(body.data() + offset, true);
            offset += 4;
            return value;
        };
        auto field = [&]() {
            const auto size = count();
            require(size <= body.size() - offset);
            Bytes result(body.begin() + offset, body.begin() + offset + size);
            offset += size;
            return result;
        };
        vendor = field();
        const auto fields = count();
        require(fields <= (body.size() - offset) / 4);
        for (uint32_t index = 0; index < fields; ++index) {
            auto raw = field();
            const auto equals = std::find(raw.begin(), raw.end(), '=');
            require(equals != raw.end());
            std::string key(raw.begin(), equals);
            for (char &letter : key)
                if (letter >= 'a' && letter <= 'z') letter -= 'a' - 'A';
            const int target = key == "TITLE" ? 0 : key == "ARTIST" ? 1 : -1;
            if (target < 0) {
                comments.push_back(std::move(raw));
            } else {
                require(!present[target]);
                present[target] = true;
                values[target] = std::string(equals + 1, raw.end());
                require(isUTF8(values[target]));
            }
        }
        require(offset == body.size());
    }

    void render(const Values &updated, bool canonical, const Reader &input, const Writer &output) const override {
        Bytes body;
        auto putField = [&](const Bytes &field) {
            appendInteger(body, static_cast<uint32_t>(field.size()), true);
            append(body, field);
        };
        const bool existing = std::any_of(blocks.begin(), blocks.end(), [](const Slice &block) {
            return block.kind[0] == 4;
        });
        putField(existing ? vendor : Bytes{'i', 'P', 'r', 'e', 'v', 'i', 'e', 'w'});
        auto count = static_cast<uint32_t>(comments.size());
        for (const auto &value : updated) if (!value.empty()) ++count;
        appendInteger(body, count, true);
        for (const auto &comment : comments) putField(comment);
        for (size_t index = 0; index < updated.size(); ++index) {
            if (updated[index].empty()) continue;
            Bytes field;
            append(field, index == 0 ? "TITLE=" : "ARTIST=");
            append(field, updated[index]);
            putField(field);
        }
        if (body.size() >= (1u << 24)) throw Failure::text;
        const bool includeTags = count != 0 || (!canonical && existing);
        size_t remaining = blocks.size() - (existing ? 1 : 0) + (includeTags ? 1 : 0);
        auto writeBlock = [&](uint8_t kind, uint64_t size) {
            Bytes header{static_cast<uint8_t>(kind | (--remaining == 0 ? 0x80 : 0))};
            appendInteger(header, static_cast<uint32_t>(size), false, 3);
            output.bytes(header);
        };
        output.bytes({'f', 'L', 'a', 'C'});
        for (const auto &block : blocks) {
            if (block.kind[0] == 4) {
                if (includeTags) {
                    writeBlock(4, body.size());
                    output.bytes(body);
                }
            } else {
                writeBlock(static_cast<uint8_t>(block.kind[0]), block.bodySize());
                output.copy(input, block.body(), block.bodySize());
            }
        }
        if (includeTags && !existing) {
            writeBlock(4, body.size());
            output.bytes(body);
        }
        output.copy(input, audio, size - audio);
    }
};

Bytes riffChunk(std::string_view code, const Bytes &body) {
    Bytes result;
    append(result, code);
    appendInteger(result, static_cast<uint32_t>(body.size()), true);
    append(result, body);
    if (body.size() % 2 != 0) result.push_back(0);
    return result;
}

struct Wave final : Format {
    std::vector<Slice> chunks;
    Bytes otherInfo;
    std::optional<uint64_t> info;

    explicit Wave(const Reader &input, uint64_t size) {
        require(size > 12 && size - 8 <= UINT32_MAX);
        const auto header = input.bytes(0, 12);
        require(code(header.data()) == "RIFF" && code(header.data() + 8) == "WAVE");
        require(integer(header.data() + 4, true) == size - 8);
        uint64_t offset = 12;
        bool hasFormat = false;
        bool hasData = false;
        while (offset < size) {
            require(size - offset >= 8 && chunks.size() < 65536);
            auto header = input.bytes(offset, 8);
            const auto kind = code(header.data());
            const uint64_t length = integer(header.data() + 4, true);
            const auto padded = length + length % 2;
            require(padded <= size - offset - 8);
            // These alternate tag/encoding layouts can supply competing field values.
            require(kind != "id3 " && kind != "ID3 " && kind != "CSET");
            if (kind == "fmt ") {
                require(!hasFormat && length >= 16);
                hasFormat = true;
            }
            if (kind == "data") {
                require(!hasData && hasFormat && length > 0);
                hasData = true;
            }
            if (kind == "LIST" && length >= 4 && code(input.bytes(offset + 8, 4).data()) == "INFO") {
                require(!info);
                info = offset;
                readInfo(input.bytes(offset + 12, length - 4));
            }
            chunks.push_back({kind, offset, padded + 8, 8});
            offset += padded + 8;
        }
        require(hasData);
    }

    void readInfo(const Bytes &body) {
        std::array<bool, 2> seen{};
        for (size_t offset = 0; offset < body.size();) {
            require(body.size() - offset >= 8);
            const auto kind = code(body.data() + offset);
            const uint64_t size = integer(body.data() + offset + 4, true);
            const uint64_t end = offset + 8 + size + size % 2;
            require(end <= body.size());
            const int target = kind == "INAM" ? 0 : kind == "IART" ? 1 : -1;
            if (target < 0) {
                otherInfo.insert(otherInfo.end(), body.begin() + offset, body.begin() + end);
            } else {
                require(!seen[target] && size > 0 && body[offset + 8 + size - 1] == 0);
                seen[target] = true;
                values[target] = std::string(body.begin() + offset + 8, body.begin() + offset + 8 + size - 1);
                require(isUTF8(values[target]));
            }
            offset = static_cast<size_t>(end);
        }
    }

    void render(const Values &updated, bool, const Reader &input, const Writer &output) const override {
        Bytes body;
        append(body, "INFO");
        append(body, otherInfo);
        for (size_t index = 0; index < updated.size(); ++index) {
            if (updated[index].empty()) continue;
            Bytes encoding;
            append(encoding, updated[index]);
            encoding.push_back(0);
            append(body, riffChunk(index == 0 ? "INAM" : "IART", encoding));
        }
        const auto metadata = body.size() == 4 ? Bytes{} : riffChunk("LIST", body);
        uint64_t size = 4 + metadata.size();
        for (const auto &chunk : chunks) if (chunk.offset != info) size += chunk.length;
        if (size > UINT32_MAX) throw Failure::text;
        Bytes header;
        append(header, "RIFF");
        appendInteger(header, static_cast<uint32_t>(size), true);
        append(header, "WAVE");
        output.bytes(header);
        for (const auto &chunk : chunks) {
            if (chunk.offset == info) output.bytes(metadata);
            else output.copy(input, chunk.offset, chunk.length);
        }
        if (!info) output.bytes(metadata);
    }
};

struct Atom {
    std::string kind;
    Bytes body;
};

std::vector<Atom> atoms(const Bytes &body, size_t offset = 0) {
    std::vector<Atom> result;
    while (offset < body.size()) {
        require(body.size() - offset >= 8 && result.size() < 65536);
        const auto size = integer(body.data() + offset);
        require(size >= 8 && size <= body.size() - offset);
        result.push_back({code(body.data() + offset + 4),
            Bytes(body.begin() + offset + 8, body.begin() + offset + size)});
        offset += size;
    }
    return result;
}

Bytes atom(std::string_view kind, const Bytes &body) {
    require(kind.size() == 4);
    if (body.size() > UINT32_MAX - 8) throw Failure::text;
    Bytes result;
    appendInteger(result, static_cast<uint32_t>(body.size() + 8));
    append(result, kind);
    append(result, body);
    return result;
}

Bytes encode(const std::vector<Atom> &children, Bytes prefix = {}) {
    for (const auto &item : children) append(prefix, atom(item.kind, item.body));
    return prefix;
}

Atom *unique(std::vector<Atom> &children, std::string_view kind) {
    Atom *result = nullptr;
    for (auto &child : children) {
        if (child.kind != kind) continue;
        require(result == nullptr);
        result = &child;
    }
    return result;
}

constexpr std::array<std::string_view, 2> appleFields{"\xa9" "nam", "\xa9" "ART"};
constexpr std::array<std::string_view, 2> quickTimeKeys{"com.apple.quicktime.title", "com.apple.quicktime.artist"};
constexpr std::array<std::string_view, 2> genericKeys{"title", "artist"};
std::string indexCode(uint32_t index) {
    Bytes bytes;
    appendInteger(bytes, index);
    return code(bytes.data());
}

void requireSelfContained(const Atom &track, const std::vector<Slice> &slices) {
    auto find = [](const Bytes &bytes, std::string_view id) {
        auto children = atoms(bytes);
        auto *child = unique(children, id);
        require(child != nullptr);
        return std::move(child->body);
    };
    const auto media = find(track.body, "mdia");
    const auto information = find(media, "minf");
    const auto dataInfo = find(information, "dinf");
    const auto references = find(dataInfo, "dref");
    require(references.size() >= 16 && integer(references.data()) == 0);
    const auto entries = atoms(references, 8);
    require(!entries.empty() && integer(references.data() + 4) == entries.size());
    for (const auto &entry : entries) {
        require((entry.kind == "url " || entry.kind == "alis") && entry.body.size() == 4 &&
            integer(entry.body.data()) == 1);
    }
    auto sampleTable = atoms(find(information, "stbl"));
    auto *offsets = unique(sampleTable, "stco");
    auto *wideOffsets = unique(sampleTable, "co64");
    require((offsets == nullptr) != (wideOffsets == nullptr));
    require(unique(sampleTable, "saio") == nullptr && unique(sampleTable, "senc") == nullptr);
    const auto &table = (offsets ? offsets : wideOffsets)->body;
    const size_t width = wideOffsets ? 8 : 4;
    require(table.size() >= 8 && integer(table.data()) == 0);
    const auto count = integer(table.data() + 4);
    require((table.size() - 8) % width == 0 && count == (table.size() - 8) / width);
    for (size_t offset = 8; offset < table.size(); offset += width) {
        const auto value = width == 8
            ? (static_cast<uint64_t>(integer(table.data() + offset)) << 32) | integer(table.data() + offset + 4)
            : integer(table.data() + offset);
        require(std::any_of(slices.begin(), slices.end(), [&](const Slice &slice) {
            return slice.kind == "mdat" && value >= slice.body() && value < slice.offset + slice.length;
        }));
    }
}

struct Movie final : Format {
    std::vector<Slice> slices;
    std::vector<Atom> movie;
    bool quickTime;
    uint64_t movieOffset = 0;
    std::array<bool, 2> seen{};

    Movie(const Reader &input, uint64_t size, bool mov) : quickTime(mov) {
        bool hasData = false;
        uint64_t offset = 0;
        while (offset < size) {
            require(size - offset >= 8 && slices.size() < 65536);
            const auto prefix = input.bytes(offset, 8);
            uint64_t length = integer(prefix.data());
            const auto kind = code(prefix.data() + 4);
            unsigned header = 8;
            if (length == 1) {
                require(size - offset >= 16);
                const auto extended = input.bytes(offset + 8, 8);
                length = (static_cast<uint64_t>(integer(extended.data())) << 32) | integer(extended.data() + 4);
                header = 16;
            }
            // An atom that extends to EOF cannot precede a relocated movie atom.
            require(length >= header && length <= size - offset);
            require(kind == "ftyp" || kind == "free" || kind == "wide" || kind == "skip" ||
                kind == "mdat" || kind == "moov");
            if (kind == "mdat" && length > header) hasData = true;
            if (kind == "moov") {
                require(movie.empty());
                movieOffset = offset;
                movie = atoms(input.bytes(offset + header, length - header));
            }
            slices.push_back({kind, offset, length, header});
            offset += length;
        }
        require(hasData && !movie.empty());
        require(unique(movie, "mvhd") != nullptr);
        bool hasTrack = false;
        for (const auto &child : movie) {
            // Reference and compressed movies can contain offsets into the original moov.
            require(child.kind != "mvex" && child.kind != "rmra" && child.kind != "cmov" && child.kind != "meco");
            if (child.kind != "trak") continue;
            requireSelfContained(child, slices);
            hasTrack = true;
        }
        require(hasTrack);
        update(movie, nullptr, false, &values, &seen);
    }

    static void textItem(const Atom &item, bool legacy, std::string &value) {
        if (legacy) {
            require(item.body.size() >= 4 && integer(item.body.data(), false, 2) == item.body.size() - 4);
            value = std::string(item.body.begin() + 4, item.body.end());
        } else {
            const auto data = atoms(item.body);
            require(data.size() == 1 && data[0].kind == "data" && data[0].body.size() >= 8);
            require(integer(data[0].body.data()) == 1);
            value = std::string(data[0].body.begin() + 8, data[0].body.end());
        }
        require(isUTF8(value));
    }

    static Bytes encodedText(std::string_view value, bool legacy) {
        Bytes text;
        if (legacy) {
            if (value.size() > UINT16_MAX) throw Failure::text;
            appendInteger(text, static_cast<uint32_t>(value.size()), false, 2);
            appendInteger(text, 0x55c4, false, 2); // packed language code for undetermined Unicode text
        } else {
            appendInteger(text, 1);
            appendInteger(text, 0);
        }
        append(text, value);
        return legacy ? text : atom("data", text);
    }

    static void fields(std::vector<Atom> &items, const std::array<std::string, 2> &keys, bool legacy,
                       const Values *updates, Values *initial, std::array<bool, 2> *seen) {
        for (size_t index = 0; index < keys.size(); ++index) {
            if (keys[index].empty()) continue;
            auto *item = unique(items, keys[index]);
            if (initial && item) {
                require(!(*seen)[index]);
                (*seen)[index] = true;
                textItem(*item, legacy, (*initial)[index]);
            }
            if (!updates) continue;
            if ((*updates)[index].empty()) {
                if (item) items.erase(items.begin() + (item - items.data()));
            } else if (item) {
                item->body = encodedText((*updates)[index], legacy);
            } else {
                items.push_back({keys[index], encodedText((*updates)[index], legacy)});
            }
        }
    }

    static const std::array<std::string, 2> &standardKeys() {
        static const std::array<std::string, 2> codes{std::string(appleFields[0]), std::string(appleFields[1])};
        return codes;
    }

    // A metadata handler defines the namespace for its item list. Preserve all other items.
    static void editMeta(Atom &metadata, const Values *updates, bool canonical,
                         Values *initial, std::array<bool, 2> *seen) {
        require(metadata.body.size() >= 4 && integer(metadata.body.data()) == 0);
        auto parts = atoms(metadata.body, 4);
        require(unique(parts, "iloc") == nullptr && unique(parts, "ipro") == nullptr);
        auto *handler = unique(parts, "hdlr");
        require(handler && handler->body.size() >= 12);
        const auto kind = code(handler->body.data() + 8);
        require(kind == "mdir" || kind == "mdta");
        auto *list = unique(parts, "ilst");
        auto entries = list ? atoms(list->body) : std::vector<Atom>{};
        auto keys = standardKeys();
        if (kind == "mdta") {
            auto *keyTable = unique(parts, "keys");
            require(keyTable && keyTable->body.size() >= 8 && integer(keyTable->body.data()) == 0);
            auto names = atoms(keyTable->body, 8);
            require(integer(keyTable->body.data() + 4) == names.size());
            keys = {};
            for (size_t index = 0; index < names.size(); ++index) {
                const auto &name = names[index];
                if (name.kind != "mdta") continue;
                const std::string value(name.body.begin(), name.body.end());
                for (size_t field = 0; field < keys.size(); ++field) {
                    if (value != quickTimeKeys[field] && value != genericKeys[field]) continue;
                    require(keys[field].empty());
                    keys[field] = indexCode(static_cast<uint32_t>(index + 1));
                }
            }
            if (updates && !canonical) {
                for (size_t index = 0; index < keys.size(); ++index) {
                    if (!keys[index].empty() || (*updates)[index].empty()) continue;
                    const bool generic = std::any_of(names.begin(), names.end(), [](const Atom &key) {
                        return key.kind == "mdta" && std::string_view(reinterpret_cast<const char *>(key.body.data()),
                            key.body.size()).find('.') == std::string_view::npos;
                    });
                    const auto name = generic ? genericKeys[index] : quickTimeKeys[index];
                    names.push_back({"mdta", Bytes(name.begin(), name.end())});
                    keys[index] = indexCode(static_cast<uint32_t>(names.size()));
                }
                Bytes prefix(4, 0);
                appendInteger(prefix, static_cast<uint32_t>(names.size()));
                keyTable->body = encode(names, std::move(prefix));
            }
            if (canonical) {
                // Exclude target declarations; the indexes of potentially opaque other items remain unchanged.
                while (!names.empty()) {
                    const auto &name = names.back();
                    const std::string value(name.body.begin(), name.body.end());
                    if (name.kind != "mdta" || (value != quickTimeKeys[0] && value != quickTimeKeys[1] &&
                        value != genericKeys[0] && value != genericKeys[1])) break;
                    names.pop_back();
                }
                Bytes prefix(4, 0);
                appendInteger(prefix, static_cast<uint32_t>(names.size()));
                keyTable->body = encode(names, std::move(prefix));
            }
        }
        fields(entries, keys, false, updates, initial, seen);
        if (!updates) return;
        if (list) list->body = encode(entries);
        else if (!entries.empty()) parts.push_back({"ilst", encode(entries)});
        if (kind == "mdir" && canonical && entries.empty() && parts.size() <= 2) {
            metadata.body.clear();
        } else {
            if (canonical) parts.erase(std::remove_if(parts.begin(), parts.end(), [](const Atom &child) {
                return child.kind == "ilst" && child.body.empty();
            }), parts.end());
            metadata.body = encode(parts, Bytes(4, 0));
        }
    }

    void update(std::vector<Atom> &children, const Values *updates, bool canonical,
                Values *initial, std::array<bool, 2> *seen) const {
        auto *userData = unique(children, "udta");
        auto items = userData ? atoms(userData->body) : std::vector<Atom>{};
        auto *nestedMeta = unique(items, "meta");
        auto *directMeta = unique(children, "meta");
        require(!(nestedMeta && directMeta));
        auto *storage = nestedMeta ? nestedMeta : directMeta;
        const bool legacy = unique(items, appleFields[0]) || unique(items, appleFields[1]);
        require(!storage || !legacy);
        if (storage) {
            editMeta(*storage, updates, canonical, initial, seen);
            if (canonical && storage->body.empty()) {
                auto &parent = nestedMeta ? items : children;
                parent.erase(parent.begin() + (storage - parent.data()));
                userData = unique(children, "udta");
            }
        } else if (legacy || quickTime) {
            fields(items, standardKeys(), true, updates, initial, seen);
        } else if (updates && (!(*updates)[0].empty() || !(*updates)[1].empty())) {
            Bytes handler(8, 0);
            append(handler, "mdir");
            append(handler, "appl");
            handler.resize(25, 0);
            Atom metadata{"meta", encode({{"hdlr", std::move(handler)}}, Bytes(4, 0))};
            editMeta(metadata, updates, false, nullptr, nullptr);
            items.push_back(std::move(metadata));
        }
        if (!updates) return;
        if (items.empty()) {
            if (userData) children.erase(children.begin() + (userData - children.data()));
        } else if (userData) {
            userData->body = encode(items);
        } else {
            children.push_back({"udta", encode(items)});
        }
    }

    void render(const Values &updated, bool canonical, const Reader &input, const Writer &output) const override {
        auto children = movie;
        update(children, &updated, canonical, nullptr, nullptr);
        const auto result = atom("moov", encode(children));
        for (const auto &slice : slices) {
            if (slice.offset == movieOffset) {
                if (canonical || slice.offset == slices.back().offset) continue;
                // Preserve the exact offsets of every other atom. The replacement movie atom is last.
                auto header = input.bytes(slice.offset, slice.header);
                std::memcpy(header.data() + 4, "free", 4);
                output.bytes(header);
                Bytes zeroes(static_cast<size_t>(std::min<uint64_t>(slice.bodySize(), 1024 * 1024)), 0);
                for (auto remaining = slice.bodySize(); remaining > 0; remaining -= zeroes.size()) {
                    zeroes.resize(static_cast<size_t>(std::min<uint64_t>(remaining, zeroes.size())));
                    output.bytes(zeroes);
                }
            } else if (!canonical || (slice.kind != "free" && slice.kind != "skip" && slice.kind != "wide")) {
                output.copy(input, slice.offset, slice.length);
            }
        }
        output.bytes(result);
    }
};

struct ArtworkRange {
    uint64_t offset;
    uint64_t length;
    uint64_t end() const { return offset + length; }
};

enum class ArtworkImage { jpeg, png };

struct EbmlElement {
    uint32_t id;
    ArtworkRange payload;
    bool unknownSize;
};

class VideoArtwork {
    static constexpr uint64_t limit = 16 * 1024 * 1024;
    static constexpr uint32_t ebmlHeader = 0x1a45dfa3;
    static constexpr uint32_t segmentID = 0x18538067;
    static constexpr uint32_t seekHead = 0x114d9b74;
    static constexpr uint32_t attachments = 0x1941a469;
    static constexpr uint32_t attachedFile = 0x61a7;

    struct Candidate {
        IPVideoArtworkRange range;
        size_t rank;
    };

    const Reader &input;
    std::array<Candidate, 8> candidates{};
    const size_t capacity;
    size_t count = 0;
    unsigned elements = 0;

    bool accepts(size_t rank) const {
        return count < capacity || rank < candidates[count - 1].rank;
    }

    void add(ArtworkRange range, size_t rank, ArtworkImage type) {
        if (!accepts(rank) || !matches(range, type)) return;
        // Insert after equal ranks so equal-priority candidates retain on-disk order.
        size_t position = count - (count == capacity ? 1 : 0);
        while (position > 0 && candidates[position - 1].rank > rank) {
            candidates[position] = candidates[position - 1];
            --position;
        }
        candidates[position] = {{range.offset, range.length}, rank};
        if (count < capacity) ++count;
    }

    bool matches(ArtworkRange range, ArtworkImage type) const {
        if (range.length <= 8 || range.length > limit) return false;
        const auto header = input.bytes(range.offset, 8);
        if (type == ArtworkImage::jpeg)
            return header[0] == 0xff && header[1] == 0xd8 && header[2] == 0xff;
        constexpr std::array<uint8_t, 8> png{0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a};
        return std::equal(png.begin(), png.end(), header.begin());
    }

    uint64_t bigEndian(ArtworkRange range) const {
        require(range.length > 0 && range.length <= 8);
        uint64_t value = 0;
        for (const auto byte : input.bytes(range.offset, range.length)) value = (value << 8) | byte;
        return value;
    }

    Slice movieAtom(uint64_t offset, uint64_t end, bool topLevel = false) {
        require(++elements <= 65536 && end - offset >= 8);
        const auto prefix = input.bytes(offset, 8);
        uint64_t length = integer(prefix.data());
        unsigned header = 8;
        if (length == 1) {
            require(end - offset >= 16);
            length = bigEndian({offset + 8, 8});
            header = 16;
        } else if (length == 0 && topLevel) {
            length = end - offset;
        }
        require(length >= header && length <= end - offset);
        return {code(prefix.data() + 4), offset, length, header};
    }

    std::optional<Slice> childAtom(const Slice &parent, std::string_view kind, unsigned skip = 0) {
        require(parent.bodySize() >= skip);
        const auto end = parent.offset + parent.length;
        for (auto offset = parent.body() + skip; offset < end;) {
            const auto child = movieAtom(offset, end);
            if (child.kind == kind) return child;
            offset += child.length;
        }
        return std::nullopt;
    }

    void movieArtwork(const Slice &meta) {
        require(meta.bodySize() >= 4);
        // ISO BMFF writes a FullBox preamble. QuickTime also permits a plain meta atom.
        const unsigned preamble = bigEndian({meta.body(), 4}) == 0 ? 4 : 0;
        const auto list = childAtom(meta, "ilst", preamble);
        if (!list) return;
        const auto listEnd = list->offset + list->length;
        for (auto offset = list->body(); offset < listEnd && accepts(0);) {
            const auto cover = movieAtom(offset, listEnd);
            offset += cover.length;
            if (cover.kind != "covr") continue;
            const auto end = cover.offset + cover.length;
            for (auto child = cover.body(); child < end && accepts(0);) {
                const auto item = movieAtom(child, end);
                child += item.length;
                if (item.kind != "data" || item.bodySize() < 8) continue;
                const auto type = bigEndian({item.body(), 4});
                const ArtworkRange picture{item.body() + 8, item.bodySize() - 8};
                if (type == 13) add(picture, 0, ArtworkImage::jpeg);
                else if (type == 14) add(picture, 0, ArtworkImage::png);
            }
        }
    }

    // Element IDs retain the marker bit. Sizes use the remaining bits.
    uint64_t vint(uint64_t &offset, uint64_t end, bool id) const {
        require(offset < end);
        const auto first = input.bytes(offset, 1)[0];
        require(first != 0);
        uint8_t marker = 0x80;
        unsigned width = 1;
        while ((first & marker) == 0) {
            marker >>= 1;
            ++width;
        }
        require(width <= (id ? 4 : 8) && width <= end - offset);
        uint64_t value = id ? first : first & (marker - 1);
        if (width > 1) {
            const auto tail = input.bytes(offset + 1, width - 1);
            for (auto byte : tail) value = (value << 8) | byte;
        }
        offset += width;
        if (!id && value == (uint64_t{1} << (7 * width)) - 1) return UINT64_MAX;
        return value;
    }

    EbmlElement element(uint64_t offset, uint64_t end) {
        require(++elements <= 65536);
        const auto id = static_cast<uint32_t>(vint(offset, end, true));
        const auto size = vint(offset, end, false);
        const auto unknown = size == UINT64_MAX;
        require(unknown || size <= end - offset);
        return {id, {offset, unknown ? end - offset : size}, unknown};
    }

    std::optional<ArtworkRange> ebmlField(ArtworkRange range, uint32_t id) {
        for (auto offset = range.offset; offset < range.end();) {
            const auto child = element(offset, range.end());
            require(!child.unknownSize);
            if (child.id == id) return child.payload;
            offset = child.payload.end();
        }
        return std::nullopt;
    }

    std::string artworkString(const std::optional<ArtworkRange> &field) const {
        if (!field || field->length > 32) return {};
        const auto bytes = input.bytes(field->offset, field->length);
        std::string value(bytes.begin(), bytes.end());
        for (auto &letter : value)
            if (letter >= 'A' && letter <= 'Z') letter += 'a' - 'A';
        return value;
    }

    void attachmentArtwork(ArtworkRange list) {
        constexpr std::array<std::string_view, 4> names{"cover", "cover_land", "small_cover", "small_cover_land"};
        for (auto offset = list.offset; offset < list.end() && accepts(0);) {
            const auto file = element(offset, list.end());
            require(!file.unknownSize);
            offset = file.payload.end();
            if (file.id != attachedFile) continue;
            const auto name = artworkString(ebmlField(file.payload, 0x466e)); // FileName
            const auto dot = name.rfind('.');
            if (dot == std::string::npos) continue;
            const auto extension = std::string_view(name).substr(dot + 1);
            const auto png = extension == "png";
            if (!png && extension != "jpg" && extension != "jpeg") continue;
            const auto stem = std::string_view(name).substr(0, dot);
            const auto rank = static_cast<size_t>(std::find(names.begin(), names.end(), stem) - names.begin());
            if (rank >= names.size() || !accepts(rank)) continue;
            const auto mime = artworkString(ebmlField(file.payload, 0x4660)); // FileMediaType
            if (mime != (png ? "image/png" : "image/jpeg")) continue;
            if (const auto picture = ebmlField(file.payload, 0x465c)) // FileData
                add(*picture, rank, png ? ArtworkImage::png : ArtworkImage::jpeg);
        }
    }

    std::optional<ArtworkRange> indexedAttachments(ArtworkRange index, ArtworkRange segment) {
        for (auto offset = index.offset; offset < index.end();) {
            const auto entry = element(offset, index.end());
            require(!entry.unknownSize);
            offset = entry.payload.end();
            if (entry.id != 0x4dbb) continue; // Seek
            const auto id = ebmlField(entry.payload, 0x53ab); // SeekID
            if (!id || id->length != 4 || bigEndian(*id) != attachments) continue;
            const auto position = ebmlField(entry.payload, 0x53ac); // SeekPosition
            if (!position) continue;
            const auto relative = bigEndian(*position);
            require(relative < segment.length);
            const auto target = element(segment.offset + relative, segment.end());
            if (target.id == attachments && !target.unknownSize) return target.payload;
        }
        return std::nullopt;
    }

public:
    VideoArtwork(const Reader &reader, size_t maximum)
        : input(reader), capacity(std::min(maximum, candidates.size())) {}

    void movie(uint64_t size) {
        for (uint64_t offset = 0; offset < size;) {
            const auto atom = movieAtom(offset, size, true);
            offset += atom.length;
            if (atom.kind != "moov") continue;
            if (const auto user = childAtom(atom, "udta"))
                if (const auto meta = childAtom(*user, "meta")) movieArtwork(*meta);
            if (accepts(0))
                if (const auto meta = childAtom(atom, "meta")) movieArtwork(*meta);
            return;
        }
    }

    void matroska(uint64_t size) {
        const auto header = element(0, size);
        require(header.id == ebmlHeader && !header.unknownSize);
        const auto type = artworkString(ebmlField(header.payload, 0x4282)); // DocType
        require(type == "matroska" || type == "webm");
        for (auto position = header.payload.end(); position < size;) {
            const auto segment = element(position, size);
            position = segment.payload.end();
            if (segment.id != segmentID) {
                require(!segment.unknownSize);
                continue;
            }
            for (auto offset = segment.payload.offset; offset < segment.payload.end();) {
                const auto child = element(offset, segment.payload.end());
                // An unbounded Cluster can only be skipped safely using the SeekHead.
                if (child.unknownSize) break;
                offset = child.payload.end();
                if (child.id == attachments) return attachmentArtwork(child.payload);
                if (child.id == seekHead)
                    if (const auto target = indexedAttachments(child.payload, segment.payload)) return attachmentArtwork(*target);
            }
        }
    }

    size_t write(IPVideoArtworkRange *ranges) const {
        for (size_t index = 0; index < count; ++index) ranges[index] = candidates[index].range;
        return count;
    }
};

} // namespace

struct IPMetadata {
    std::unique_ptr<Format> format;
};

int ip_metadata_open(const char *format, uint64_t size, IPMetadataRead read, void *context, IPMetadata **result) {
    *result = nullptr;
    try {
        const Reader input{read, context};
        const std::string_view extension(format);
        std::unique_ptr<Format> document;
        if (extension == "flac") document = std::make_unique<Flac>(input, size);
        else if (extension == "wav") document = std::make_unique<Wave>(input, size);
        else if (extension == "m4a" || extension == "mp4" || extension == "mov")
            document = std::make_unique<Movie>(input, size, extension == "mov");
        else throw Failure::unsupported;
        *result = new IPMetadata{std::move(document)};
        return 0;
    } catch (Failure error) {
        return static_cast<int>(error);
    } catch (const std::bad_alloc &) {
        return static_cast<int>(Failure::io);
    }
}

void ip_metadata_close(IPMetadata *metadata) { delete metadata; }
const char *ip_metadata_title(const IPMetadata *metadata) { return metadata->format->values[0].c_str(); }
const char *ip_metadata_artist(const IPMetadata *metadata) { return metadata->format->values[1].c_str(); }

int ip_metadata_render(const IPMetadata *metadata, const char *title, const char *artist,
                       IPMetadataRead read, void *input, IPMetadataWrite write, void *output) {
    try {
        Values values;
        if (title && artist) {
            values = {title, artist};
            for (const auto &value : values)
                if (value.size() > 1024 * 1024 || !isUTF8(value)) throw Failure::text;
        }
        metadata->format->render(values, title == nullptr, {read, input}, {write, output});
        return 0;
    } catch (Failure error) {
        return static_cast<int>(error);
    } catch (const std::bad_alloc &) {
        return static_cast<int>(Failure::io);
    }
}

size_t ip_video_artwork(const char *format, uint64_t size, IPMetadataRead read, void *context,
                        IPVideoArtworkRange *ranges, size_t capacity) {
    if (!format || !read || !ranges || capacity == 0) return 0;
    try {
        const Reader input{read, context};
        VideoArtwork parser(input, capacity);
        const std::string_view extension(format);
        if (extension == "mp4" || extension == "mov") parser.movie(size);
        else if (extension == "mkv" || extension == "webm") parser.matroska(size);
        return parser.write(ranges);
    } catch (Failure) {
        return 0;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}
