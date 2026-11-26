package main

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"

	. "github.com/onsi/ginkgo/v2"
)

func intp(v int) *int           { return &v }
func floatp(v float64) *float64 { return &v }

var _ = Describe("image search needs translation", func() {
	It("image search needs translation", func() {
		for phrase, want := range map[string]bool{
			"a red car at night":  false,
			"سرخ گاڑی رات کو":     true,
			"surkh gaari raat ko": false, // Roman Urdu is Latin script: searched as written
			"red car سرخ":         true,
			"2024 12 07 #1":       false,
			"खाली सड़क":           true,
			"café terrace":        false,
			"":                    false,
		} {
			if got := needsTranslation(phrase); got != want {
				Fail(fmt.Sprintf("needsTranslation(%q) = %v, want %v", phrase, got, want))
			}
		}
	})
})

var _ = Describe("image search clean translation", func() {
	It("image search clean translation", func() {
		if got := cleanTranslation("\n  \"A red car at night\"  \nNote: literal"); got != "A red car at night" {
			Fail(fmt.Sprintf("got %q", got))
		}
		if got := cleanTranslation("   "); got != "" {
			Fail(fmt.Sprintf("empty input should stay empty, got %q", got))
		}
		long := strings.Repeat("x", 900)
		if got := cleanTranslation(long); len([]rune(got)) != 512 {
			Fail(fmt.Sprintf("translation not cut to 512 characters: %d", len([]rune(got))))
		}
	})
})

var _ = Describe("image search coverage statement", func() {
	It("image search coverage statement", func() {
		got := coverageStatement(imageCoverage{ImagesInCase: 25, ImagesIndexed: 20, ImagesFailed: 2, ImagesIdenticalReupload: 3})
		for _, want := range []string{"Searched 20 of 25 images", "3 have not been processed yet", "2 could not be processed", "3 more are re-uploads"} {
			if !strings.Contains(got, want) {
				Fail(fmt.Sprintf("statement %q lacks %q", got, want))
			}
		}
		plain := coverageStatement(imageCoverage{ImagesInCase: 4, ImagesIndexed: 4})
		if plain != "Searched 4 of 4 images in this case." {
			Fail(fmt.Sprintf("complete coverage statement: %q", plain))
		}
	})
})

var _ = Describe("image search bit string and vector literal", func() {
	It("image search bit string and vector literal", func() {
		bits, err := bitString(strings.Repeat("ff", 16) + strings.Repeat("00", 16))
		if err != nil || len(bits) != 256 || bits[:128] != strings.Repeat("1", 128) || bits[128:] != strings.Repeat("0", 128) {
			Fail(fmt.Sprintf("bitString: %v %q", err, bits))
		}
		if _, err := bitString("zz"); err == nil {
			Fail("a short or non-hex hash must be refused")
		}
		if got := vectorLiteral([]float64{0.5, -1, 0.25}); got != "[0.5,-1,0.25]" {
			Fail(fmt.Sprintf("vectorLiteral: %s", got))
		}
	})
})

var _ = Describe("merge copy hits keeps the strongest tier and counts the edge", func() {
	It("merge copy hits keeps the strongest tier and counts the edge", func() {
		identical := []imageSearchHit{{EvidenceID: "a"}}
		byHash := []imageSearchHit{
			{EvidenceID: "a", HashDistance: intp(0)},  // also the identical file: stays identical
			{EvidenceID: "b", HashDistance: intp(12)}, // inside the distance
			{EvidenceID: "c", HashDistance: intp(94)}, // just outside 91
			{EvidenceID: "d", HashDistance: intp(80)}, // inside
		}
		byVector := []imageSearchHit{
			{EvidenceID: "b", CosineDistance: floatp(0.01)}, // already same_image
			{EvidenceID: "e", CosineDistance: floatp(0.15)}, // same photograph
			{EvidenceID: "f", CosineDistance: floatp(0.22)}, // just outside 0.205
			{EvidenceID: "c", CosineDistance: floatp(0.20)}, // the hash missed it but the vector catches it
		}
		matches, beyond := mergeCopyHits(identical, byHash, byVector, 91, 0.205)
		order := []string{}
		tiers := map[string]string{}
		for _, m := range matches {
			order = append(order, m.EvidenceID)
			tiers[m.EvidenceID] = m.Tier
		}
		if strings.Join(order, ",") != "a,b,d,e,c" {
			Fail(fmt.Sprintf("order %v (identical, then same image nearest first, then same photograph nearest first)", order))
		}
		want := map[string]string{"a": "identical_file", "b": "same_image", "d": "same_image", "e": "same_photograph", "c": "same_photograph"}
		for id, tier := range want {
			if tiers[id] != tier {
				Fail(fmt.Sprintf("%s is %s, want %s", id, tiers[id], tier))
			}
		}
		if beyond != 1 { // f only: c was rescued by the vector tier
			Fail(fmt.Sprintf("just-outside count %d, want 1", beyond))
		}
		for i, m := range matches {
			if m.Rank != i+1 || m.TierLabel == "" {
				Fail(fmt.Sprintf("rank or label missing on %+v", m))
			}
		}
		if matches[1].CosineDistance == nil || *matches[1].CosineDistance != 0.01 {
			Fail("b should carry both measurements")
		}
	})
})

var _ = Describe("image search handler validation", func() {
	It("image search handler validation", func() {
		handler := imageCaseSearchHandlerWith(imageSearchDeps{settings: imageSearchSettings{}})
		cases := []struct {
			name, method, target string
			want                 int
		}{
			{"method", http.MethodPut, "/images/search?kind=by_words&collection_id=c", http.StatusMethodNotAllowed},
			{"bad top_k", http.MethodGet, "/images/search?kind=by_words&q=x&collection_id=c&top_k=0", http.StatusBadRequest},
			{"top_k too large", http.MethodGet, "/images/search?kind=by_words&q=x&collection_id=c&top_k=101", http.StatusBadRequest},
			{"missing collection", http.MethodGet, "/images/search?kind=by_words&q=x", http.StatusBadRequest},
			{"no database", http.MethodGet, "/images/search?kind=by_words&q=x&collection_id=c", http.StatusServiceUnavailable},
			{"post of another kind", http.MethodPost, "/images/search?kind=by_words&collection_id=c", http.StatusBadRequest},
		}
		for _, c := range cases {
			recorder := httptest.NewRecorder()
			handler.ServeHTTP(recorder, httptest.NewRequest(c.method, c.target, nil))
			if recorder.Code != c.want {
				Fail(fmt.Sprintf("%s: status %d, want %d (%s)", c.name, recorder.Code, c.want, recorder.Body.String()))
			}
		}
	})
})

var _ = Describe("image search handler refuses a forged collection", func() {
	It("image search handler refuses a forged collection", func() {
		handler := imageCaseSearchHandlerWith(imageSearchDeps{})
		request := httptest.NewRequest(http.MethodGet, "/images/search?kind=by_words&q=x&collection_id=someone-elses", nil)
		request = request.WithContext(context.WithValue(request.Context(), forensicPrincipalContextKey{}, forensicPrincipal{
			Authenticated: true, TenantID: "t1", ActorID: "analyst", SubjectID: "s", ActorRole: "user", CollectionID: "mine",
		}))
		recorder := httptest.NewRecorder()
		handler.ServeHTTP(recorder, request)
		if recorder.Code != http.StatusForbidden {
			Fail(fmt.Sprintf("a collection other than the authorised one must be refused, got %d", recorder.Code))
		}
	})
})

var _ = Describe("image search actor for the log", func() {
	It("image search actor for the log", func() {
		if got := imageSearchActor(forensicScope{ActorID: "analyst-7"}); got != "analyst-7" {
			Fail(fmt.Sprint(got))
		}
		if got := imageSearchActor(forensicScope{SubjectID: "s"}); got != "s" {
			Fail(fmt.Sprint(got))
		}
		if got := imageSearchActor(forensicScope{}); got != "unauthenticated" {
			Fail(fmt.Sprint(got))
		}
	})
})

var _ = Describe("append similar keeps copies first and never lists an image twice", func() {
	It("append similar keeps copies first and never lists an image twice", func() {
		copies := []imageSearchHit{{EvidenceID: "a", Tier: "same_image", Rank: 1}, {EvidenceID: "b", Tier: "same_photograph", Rank: 2}}
		d := func(v float64) *float64 { return &v }
		similar := []imageSearchHit{
			{EvidenceID: "a", CosineDistance: d(0.0)}, // already a copy
			{EvidenceID: "c", CosineDistance: d(0.2)},
			{EvidenceID: "d", CosineDistance: d(0.4)},
			{EvidenceID: "e", CosineDistance: d(0.6)},
			{EvidenceID: "c", CosineDistance: d(0.2)}, // repeated by a second chunk
		}
		got := appendSimilar(copies, similar, 2, 0.5)
		order := []string{}
		for _, h := range got {
			order = append(order, h.EvidenceID+":"+h.Tier)
		}
		if strings.Join(order, ",") != "a:same_image,b:same_photograph,c:similar,d:similar" {
			Fail(fmt.Sprintf("order %v", order))
		}
		if got[2].Rank != 3 || got[3].Rank != 4 || got[2].Similarity == nil || *got[2].Similarity != 0.8 || got[2].TierLabel == "" {
			Fail(fmt.Sprintf("ranks or similarity wrong: %+v %+v", got[2], got[3]))
		}
	})
})

var _ = Describe("append similar drops what is not similar enough", func() {
	It("append similar drops what is not similar enough", func() {
		d := func(v float64) *float64 { return &v }
		similar := []imageSearchHit{{EvidenceID: "x", CosineDistance: d(0.20)}, {EvidenceID: "y", CosineDistance: d(0.46)}, {EvidenceID: "z", CosineDistance: d(0.30)}}
		got := appendSimilar(nil, similar, 10, 0.70)
		if len(got) != 2 || got[0].EvidenceID != "x" || got[1].EvidenceID != "z" {
			Fail(fmt.Sprintf("only images at least 0.70 similar may be listed, got %+v", got))
		}
		if none := appendSimilar(nil, []imageSearchHit{{EvidenceID: "q", CosineDistance: d(0.45)}}, 10, 0.70); len(none) != 0 {
			Fail("an unrelated picture must not get a similar list")
		}
	})
})
