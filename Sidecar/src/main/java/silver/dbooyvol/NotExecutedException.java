package silver.dbooyvol;

import java.sql.SQLException;

/**
 * A failure that happened before the statement was handed to the database
 * driver. The client may safely retry the same request after reconnecting,
 * because no side effect could have occurred.
 */
public final class NotExecutedException extends SQLException {
    public NotExecutedException(String message) {
        super(message);
    }

    public NotExecutedException(String message, Throwable cause) {
        super(message, cause);
    }

    public NotExecutedException(SQLException cause) {
        super(cause.getMessage(), cause.getSQLState(), cause.getErrorCode(), cause);
    }
}
