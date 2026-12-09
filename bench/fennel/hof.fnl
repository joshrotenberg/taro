;; Higher-order map/filter/reduce with fresh closures on every round.
(fn map [xs f]
  (local out [])
  (each [_ x (ipairs xs)]
    (table.insert out (f x)))
  out)

(fn filter [xs keep]
  (local out [])
  (each [_ x (ipairs xs)]
    (when (keep x)
      (table.insert out x)))
  out)

(fn reduce [xs f init]
  (var acc init)
  (each [_ x (ipairs xs)]
    (set acc (f acc x)))
  acc)

(fn run [n rounds]
  (local xs [])
  (for [i 1 n]
    (table.insert xs i))
  (var total 0)
  (for [r 1 rounds]
    (local k (% r 7))
    (local ys (map xs (fn [x] (+ (* x 3) k))))
    (local zs (filter ys (fn [y] (= (% y 2) 0))))
    (set total (% (+ total (reduce zs (fn [a b] (+ a b)) 0)) 1000000007)))
  total)

(print (string.format "hof(10000, 1000) = %d" (run 10000 1000)))
