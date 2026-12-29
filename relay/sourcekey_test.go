package main

import "testing"

func TestSourceKey(t *testing.T) {
	cases := map[string]string{
		"203.0.113.9":                           "203.0.113.9",
		"2001:db8:6322:6492:68f8:9cc:2790:e010": "2001:db8:6322:6492::/64",
		"2001:db8:6322:6492::1":                 "2001:db8:6322:6492::/64",
		"::ffff:1.2.3.4":                        "1.2.3.4",
	}
	for in, want := range cases {
		if got := sourceKey(in); got != want {
			t.Errorf("sourceKey(%q) = %q, want %q", in, got, want)
		}
	}
}
