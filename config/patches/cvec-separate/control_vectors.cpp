#include "basalt/models/qwen4exp/shared_names.hpp"
#include "control_vectors.hpp"

#include "basalt/artifact/gguf_reader.hpp"
#include "basalt/models/qwen4exp/decode/layout.hpp"
#include "basalt/models/qwen4exp/kernels/cvec.hpp"
#include "basalt/log.hpp"
#include "basalt/models/qwen4exp/options.hpp"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <string>
#include <vector>

namespace basalt::models::qwen4exp::cli {

// --control-vector-scaled: llama.cpp's `common_control_vector_load` (every file's `direction.<l>` times its scale,
// summed; layer 0 has none) and `llama_adapter_cvec::apply` with the projection-mode patch (project: the unit
// direction and its norm as the scale), into the tables `cvec_upload` takes.  `summary` is what INFO reports.
// --cvec-combine separate instead keeps up to two files' directions apart: each becomes its own table, and the
// kernel applies them as two passes per layer, in order - the rank-2 form Qwen4's refusal vectors need (SC117's
// abliteration edits two directions per layer; summed, they would blend into one).
bool load_control_vectors(const Options& o, const basalt::core::ModelGeometry& g, std::string& summary, std::string& err) {
    const int64_t L = g.n_layers, N = g.n_embd;
    const bool separate = o.cvec_combine != 0;
    std::vector<float> data((size_t) (L * N), 0.0f), data2((size_t) (L * N), 0.0f);
    std::vector<bool> have((size_t) L, false), have2((size_t) L, false);
    int file_at = 0;
    for (const auto& [path, scale] : o.cvec_files) {
        if (separate && file_at > 1) {
            err = "--cvec-combine separate takes at most two vector files, got " + std::to_string(o.cvec_files.size());
            return false;
        }
        try {
            basalt::GgufFile f(path);
            const basalt::MetaValue* arch = f.get("general.architecture");
            if (arch == nullptr || arch->s != "controlvector") {
                err = path + ": not a control vector GGUF (general.architecture is not 'controlvector')";
                return false;
            }
            const basalt::MetaValue* hint = f.get("controlvector.model_hint");
            if (hint != nullptr && hint->s != "qwen4exp")
                basalt::log::warn("basalt generate", "%s was made for '%s', not qwen4exp", path.c_str(), hint->s.c_str());
            int found = 0;
            for (const basalt::TensorInfo& t : f.tensors()) {
                if (t.name.rfind("direction.", 0) != 0) continue;
                const long l = std::strtol(t.name.c_str() + 10, nullptr, 10);
                if (l < 1 || l >= L) continue;   // layer 0 has no vector; past the model is ignored, as in llama.cpp
                if (t.type != 0 || t.elements() != (uint64_t) N) {
                    err = path + ": " + t.name + " must be " + std::to_string((long long) N) + " f32";
                    return false;
                }
                const float* src = reinterpret_cast<const float*>(f.tensor_data(t));
                std::vector<float>& dst = (separate && file_at == 1) ? data2 : data;
                std::vector<bool>& hv = (separate && file_at == 1) ? have2 : have;
                for (int64_t j = 0; j < N; ++j) dst[(size_t) (l * N + j)] += scale * src[j];
                hv[(size_t) l] = true;
                ++found;
            }
            if (found == 0) { err = path + ": no direction.<layer> tensors"; return false; }
        } catch (const std::exception& e) {
            err = e.what();
            return false;
        }
        ++file_at;
    }
    const int first = o.cvec_first <= 0 ? 1 : o.cvec_first;
    const int last = (o.cvec_last <= 0 || o.cvec_last >= L) ? (int) L - 1 : o.cvec_last;
    const int single = o.cvec_mode == 0 ? o.cvec_single : -1;
    if (single >= 0 && (single >= L || !have[(size_t) single])) {
        err = "--cvec-dir single:" + std::to_string(single) + ": the vector has no direction for that layer";
        return false;
    }
    std::vector<float> dir((size_t) (L * N), 0.0f), s((size_t) L, 0.0f);
    std::vector<float> dir2((size_t) (L * N), 0.0f), s2((size_t) L, 0.0f);
    int steered = 0, steered2 = 0;
    for (int64_t l = first; l <= last; ++l) {
        const int64_t src = single >= 0 ? single : l;
        if (have[(size_t) src]) {
            const float* d = data.data() + (size_t) (src * N);
            if (o.cvec_mode == 0) {
                double nrm = 0.0;
                for (int64_t j = 0; j < N; ++j) nrm += (double) d[j] * d[j];
                nrm = std::sqrt(nrm);
                if (nrm > 0.0) {
                    s[(size_t) l] = (float) nrm;
                    for (int64_t j = 0; j < N; ++j) dir[(size_t) (l * N + j)] = (float) (d[j] / nrm);
                }
            } else {
                s[(size_t) l] = 1.0f;
                std::copy(d, d + N, dir.begin() + (size_t) (l * N));
            }
        }
        if (separate && have2[(size_t) src]) {
            const float* d = data2.data() + (size_t) (src * N);
            if (o.cvec_mode == 0) {
                double nrm = 0.0;
                for (int64_t j = 0; j < N; ++j) nrm += (double) d[j] * d[j];
                nrm = std::sqrt(nrm);
                if (nrm > 0.0) {
                    s2[(size_t) l] = (float) nrm;
                    for (int64_t j = 0; j < N; ++j) dir2[(size_t) (l * N + j)] = (float) (d[j] / nrm);
                }
            } else {
                s2[(size_t) l] = 1.0f;
                std::copy(d, d + N, dir2.begin() + (size_t) (l * N));
            }
        }
        if (s[(size_t) l] != 0.0f || s2[(size_t) l] != 0.0f) ++steered;
        if (s2[(size_t) l] != 0.0f) ++steered2;
    }
    if (steered == 0) { err = "the control vector has no direction in layers " + std::to_string(first) + ".." + std::to_string(last); return false; }
    if (!basalt::kernels::cvec_upload(dir, s, o.cvec_mode, first, last, N, g.hc, err,
                                      separate ? dir2 : std::vector<float>(), separate ? s2 : std::vector<float>()))
        return false;
    summary = std::string(o.cvec_mode == 0 ? "project" : "add") + ":" + std::to_string(first) + "-" + std::to_string(last) +
              (single >= 0 ? ":single" + std::to_string(single) : "") + (separate ? ":separate" : "");
    // the line llama.cpp's patched build prints, so a log shows the same thing
    const std::string combine_note = separate
        ? (std::string(", combine = separate") + (steered2 > 0 ? " (" + std::to_string(steered2) + " second directions)" : ""))
        : std::string();
    basalt::log::info("basalt generate", "control vector mode = %s, dir = %s, layers %d..%d (%d steered)%s",
                 o.cvec_mode == 0 ? "project" : "add", single >= 0 ? "single" : "per-layer", first, last, steered,
                 combine_note.c_str());
    return true;
}

}  // namespace basalt::models::qwen4exp::cli
