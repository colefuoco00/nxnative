// DM_PSO_KEEP's limits (nvn_keep.h): how many prewarmed pipelines are loaded, at which headroom the load stops, and when the rotation leaves them alone. No Metal
#include "../nvn/nvn_keep.h"
#include <stdio.h>
#include <string.h>
static int n, bad;
#define CHECK(c, what) do { n++; if (!(c)) { bad++; printf("FAIL: %s\n", what); } } while (0)
int main(void) {
    const uint64_t G = 1ull << 30;
    CHECK(nvn_keep_rows(NULL, 1) == 14000 && nvn_keep_rows("", 1) == 14000, "iOS loads 14,000 rows by default");
    CHECK(nvn_keep_rows(NULL, 0) == 0, "the Mac loads none by default");
    CHECK(nvn_keep_rows("0", 1) == 0, "0 turns it off");
    CHECK(nvn_keep_rows("500", 0) == 500, "a number is taken on the Mac too");
    CHECK(nvn_keep_rows("-3", 1) == 14000 && nvn_keep_rows("12x", 1) == 14000 && nvn_keep_rows("99999999999999999999999", 1) == 14000, "anything else is the default");
    CHECK(nvn_keep_floor(0) == 0 && nvn_keep_floor(3 * G) == 0 && nvn_keep_floor(5 * G) == 0, "no room: nothing is loaded");
    CHECK(nvn_keep_floor(6 * G) == 5 * G, "5 GB are left when there is less than 6.5");
    CHECK(nvn_keep_floor(8 * G) == 8 * G - 3 * G / 2, "1.5 GB at most are spent");
    CHECK(nvn_keep_floor(13 * G / 2) == 5 * G, "both limits meet at 6.5 GB");
    for (uint64_t a = 5 * G + 1; a < 20 * G; a += G / 7) CHECK(nvn_keep_floor(a) >= 5 * G && nvn_keep_floor(a) < a, "the floor is under the headroom and leaves 5 GB");
    CHECK(nvn_keep_hold(14000, 0, 4 * G) && nvn_keep_hold(14000, 0, 2 * G), "with headroom the pipelines stay");
    CHECK(!nvn_keep_hold(14000, 0, 2 * G - 1), "short of memory the rotation runs");
    CHECK(!nvn_keep_hold(0, 0, 9 * G), "with nothing loaded at start the rotation runs");
    CHECK(!nvn_keep_hold(14000, 1, 9 * G), "DM_PSO_CACHE_CAP set by hand holds");
    const char *l = "# head\nR\t1\n\nC\t2\n# mid\nR\t3\nR\t4";
    size_t ln = strlen(l);
    CHECK(nvn_keep_cut(l, ln, 2) == (size_t)(strstr(l, "R\t3") - l), "the cut falls after two rows, comments and empty lines not counted");
    CHECK(nvn_keep_cut(l, ln, 3) == (size_t)(strstr(l, "R\t4") - l), "a last row with no newline is left out");
    CHECK(nvn_keep_cut(l, ln, 4) == ln && nvn_keep_cut(l, ln, 99) == ln, "a list with no more rows is whole");
    CHECK(nvn_keep_cut(l, 0, 3) == 0 && nvn_keep_cut("R\t1\n", 4, 1) == 4, "an empty list, and one row");
    CHECK(nvn_keep_count(l, ln) == 4 && nvn_keep_count(l, 0) == 0 && nvn_keep_count("R\t1\r\n\r\nC\t2\r\n", 12) == 2, "the rows counted are the ones the cut counts");
    CHECK(nvn_keep_whole(36 * G, 0, 0) && nvn_keep_whole(25 * G + G / 2, 21 * G / 2, 0), "with room on the disk the whole list is prepared");
    CHECK(!nvn_keep_whole(36 * G - 1, 0, 0) && !nvn_keep_whole(23 * G / 2, 21 * G / 2, 0), "short of disk only the rows kept are");
    CHECK(!nvn_keep_whole(0, 90 * G, 0), "a disk that cannot be read counts as short");
    CHECK(nvn_keep_whole(0, 0, 1), "a whole list prepared before stays");
    printf("t_keep: %d checks, %d failed\n", n, bad);
    return bad != 0;
}
