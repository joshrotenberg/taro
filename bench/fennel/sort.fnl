;; Fill arrays with a Park-Miller sequence, then sort with the default order and with a comparator.
(fn randoms [n seed]
  (local xs [])
  (var s seed)
  (for [_ 1 n]
    (set s (% (* s 16807) 2147483647))
    (table.insert xs s))
  xs)

(fn checksum [xs]
  (var sum 0)
  (for [i 1 (length xs) 97]
    (set sum (% (+ (* sum 31) (. xs i)) 1000000007)))
  sum)

(fn run [n]
  (local up (randoms n 42))
  (table.sort up)
  (local down (randoms n 7))
  (table.sort down (fn [a b] (> a b)))
  (+ (checksum up) (checksum down)))

(print (string.format "sort(1000000) = %d" (run 1000000)))
