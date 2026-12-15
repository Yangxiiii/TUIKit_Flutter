package com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.config;

/** 约定录制页、预览页与调用方之间的参数和结果。 */
public class VideoRecorderConstants {
    public static final String PARAM_NAME_RECORD_TYPE = "recordType";
    public static final String PARAM_NAME_EDIT_FILE_PATH = "editFilePath";
    public static final String PARAM_NAME_EDITED_FILE_PATH = "editedFilePath";
    public static final String PARAM_NAME_EDIT_FILE_RATIO = "recordFileRatio";
    public static final String PARAM_NAME_IS_RECODE_FILE = "isRecordFile";
    /** 相册仅接收录像文件，预览确认使用「完成」文案。 */
    public static final String PARAM_NAME_RETURN_TO_ALBUM = "returnToAlbum";

    public static final String RESULT_NAME_RECORD_TYPE = "recordType";
    public static final String RESULT_NAME_RECORD_DURATION = "recordDuration";

    public static final int RECORD_TYPE_VIDEO = 0;
    public static final int RECORD_TYPE_PHOTO = 1;
}
