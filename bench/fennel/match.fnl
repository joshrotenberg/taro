;; Pattern matching on tagged tables and on [x y] pairs with guards.
(fn make-shapes [n]
  (local shapes [])
  (for [i 1 n]
    (local k (% i 5))
    (table.insert shapes
      (if (= k 0) {:kind :circle :r (% i 10)}
          (= k 1) {:kind :rect :w (% i 7) :h (% i 3)}
          (= k 2) {:kind :tri :base (% i 9) :height 4}
          (= k 3) [(% i 4) (% i 3)]
          {:kind :point})))
  shapes)

(fn score [s]
  (case s
    {:kind :circle : r} (* 3 r r)
    {:kind :rect : w : h} (* w h)
    {:kind :tri :base b :height h} (/ (* b h) 2)
    [0 0] 1
    [x 0] x
    (where [x y] (> x y)) (- x y)
    [x y] (+ x y)
    _ 0))

(fn run [n rounds]
  (local shapes (make-shapes n))
  (var total 0)
  (for [_ 1 rounds]
    (each [_ s (ipairs shapes)]
      (set total (+ total (score s)))))
  total)

(print (string.format "match(10000, 1000) = %d" (run 10000 1000)))
