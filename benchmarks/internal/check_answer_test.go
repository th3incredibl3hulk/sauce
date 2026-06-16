package main

import (
	"testing"
)

func TestCheckAnswer_ExactNumber(t *testing.T) {
	tests := []struct {
		name     string
		output   string
		expected string
		want     bool
	}{
		{
			name:     "decimal 1400.0 matches integer 1400",
			output:   "the answer is 1400.0",
			expected: "1400",
			want:     true,
		},
		{
			name:     "integer 1400 still matches 1400",
			output:   "the answer is 1400",
			expected: "1400",
			want:     true,
		},
		{
			name:     "1400.9 rounds to 1401",
			output:   "the answer is 1400.9",
			expected: "1401",
			want:     true,
		},
		{
			name:     "1400.6 matches 1400 via integer substring before dot",
			output:   "the answer is 1400.6",
			expected: "1400",
			want:     true,
		},
		{
			name:     "99.7 rounds to 100 via decimal match",
			output:   "the answer is 99.7",
			expected: "100",
			want:     true,
		},
		{
			name:     "99.2 does not match 100",
			output:   "the answer is 99.2",
			expected: "100",
			want:     false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, reason := checkAnswer(tt.output, tt.expected, "exact_number", 0)
			if got != tt.want {
				t.Errorf("checkAnswer(%q, %q, \"exact_number\", 0) = %v (%s), want %v",
					tt.output, tt.expected, got, reason, tt.want)
			}
		})
	}
}
