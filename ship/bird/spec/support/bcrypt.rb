# Speed up BCrypt in tests by using the minimum cost factor.
BCrypt::Engine.cost = BCrypt::Engine::MIN_COST if defined?(BCrypt)
